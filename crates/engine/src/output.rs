//! Playback, independent of the operating system.
//!
//! Everything between the decoded track and the device buffers lives here: the processing
//! chain on its render thread, the lock-free hand-off to the realtime callback, DoP packing
//! (of a DSD track's own bits, or of PCM the render thread encodes to DSD), sample format
//! conversion, position, seek and meters. A backend (CoreAudio on macOS, WASAPI
//! on Windows, ALSA on Linux) only finds the device, sets its rate and format, and calls
//! [`Shared::render`] from its realtime callback with the device's buffers.

use crate::channels::{Route, Speaker};
use std::borrow::Cow;
use std::cell::UnsafeCell;
use std::sync::{Arc, Mutex};
use std::sync::atomic::{AtomicBool, AtomicPtr, AtomicU8, AtomicU32, AtomicU64, AtomicUsize, Ordering};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use anyhow::{Result, bail};

use crate::decode::{DsdSource, Track};
use crate::dsd::{DOP_IDLE, PCM_GAIN};
use crate::dsp::crossfeed::CrossfeedLevel;
use crate::dsp::dsd_encode::{DsdOut, Encoder};
use crate::dsp::lossy::LossyPlan;
use crate::dsp::loudness::Level;
use crate::dsp::eq::{EqPreset, EqStage, IirPlan, Phase};
use crate::dsp::fir::{FirControl, FirDesigner};
use crate::dsp::upsample::FilterSpec;
use crate::dsp::{Chain, DspSettings, Upsample};
use crate::rate::{RateDecision, RateRange, choose_device_rate, upsample_target};
use crate::render_helper::Helper;
use crate::ring::Ring;

#[cfg(target_os = "macos")]
pub use crate::coreaudio::{Device, DeviceInfo, Player, output_devices};
#[cfg(windows)]
pub use crate::wasapi_out::{Device, DeviceInfo, Player, output_devices};
#[cfg(target_os = "ios")]
pub use crate::ios_out::{Device, DeviceInfo, Player, dop_blocker, output_devices, system_volume, wired_slider_volume};
#[cfg(target_os = "android")]
pub use crate::android_out::{Device, DeviceInfo, Player, output_devices};
#[cfg(target_os = "linux")]
pub use crate::linux_out::{Device, DeviceInfo, Player, output_devices};

/// The system volume (0…1), where the OS may scale our samples with it (iOS). None elsewhere:
/// on a Mac or PC in exclusive mode the OS volume doesn't touch the stream.
#[cfg(not(target_os = "ios"))]
pub fn system_volume() -> Option<f32> {
    None
}

/// The iOS slider on a wired output (see ios_out); None elsewhere.
#[cfg(not(target_os = "ios"))]
pub fn wired_slider_volume() -> Option<f32> {
    None
}

/// Why DSD can't go out as DoP right now, if something system-wide prevents it (iOS: volume).
#[cfg(not(target_os = "ios"))]
pub fn dop_blocker() -> Option<crate::UserError> {
    None
}

// ---------------------------------------------------------------------------------------------
// Types shared by every backend
// ---------------------------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Transport {
    BuiltIn,
    Usb,
    Bluetooth,
    Hdmi,
    DisplayPort,
    Thunderbolt,
    AirPlay,
    Aggregate,
    Virtual,
    /// A network player we stream to (UPnP/DLNA): the samples reach it exactly, over TCP.
    Network,
    Other(u32),
}

impl Transport {
    /// Can audio reach this device without being lossy-compressed or remixed by the OS?
    /// (Bluetooth re-encodes to AAC/SBC; AirPlay goes over the network.)
    pub fn can_be_bit_perfect(self) -> bool {
        !matches!(self, Self::Bluetooth | Self::AirPlay | Self::Aggregate | Self::Virtual)
    }
}

/// One concrete PCM format a device stream can run in.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct StreamFormat {
    pub sample_rate: f64,
    pub bits: u32,
    pub float: bool,
    pub channels: u32,
    /// Non-mixable = the OS passes our samples straight through ("integer mode").
    pub non_mixable: bool,
}

#[derive(Debug, Clone)]
pub struct PlayOptions {
    /// Exclusive access (hog mode / WASAPI exclusive). Off = the system mixer may touch it.
    pub exclusive: bool,
    /// Sound processing. Default (all off) keeps the bit-perfect path.
    pub dsp: DspSettings,
    /// Where to start, in seconds — so a restart (new device or settings) resumes in place
    /// without a blip of the track's beginning.
    pub start_at: f64,
    pub start_paused: bool,
    /// Fade over a few milliseconds where playback is cut off or picked up mid-sound (pause,
    /// seek, stop), instead of a click. A track playing through, and a gapless join, are never
    /// touched. Off for a network stream: there the player on the other end does the pausing.
    pub fades: bool,
    /// The DSD wire (a DSD track's own bits, or PCM encoded to DSD) goes to a USB DAC on our
    /// own driver natively instead of as DoP. Android only; every other output ignores it. The
    /// app sets it only for a DAC the listener chose Native for, at a rate it carries
    /// natively, so where it is set a DoP plan means native.
    pub native_dsd: bool,
    /// The listener put this output in Bit-perfect mode (the app passes its processing by):
    /// Android's own outputs try the track's own rate as `native_rate::Mode::Always` does,
    /// whatever the native-rate setting is. Android only; every other output ignores it.
    pub bit_perfect_mode: bool,
    /// Take up a crossfade the playback before this one was in the middle of (see
    /// [`Playback::crossfade_rest`]), where this track starts inside its overlap.
    pub crossfade: Option<CrossfadeRest>,
    /// Open no output: the player only holds the track and its place, paused, as one whose output
    /// was given back in a long pause, and Play starts it anew. iPhone only, for a track loaded
    /// while a call or another app has the audio; every other output ignores it.
    pub no_output: bool,
}

impl Default for PlayOptions {
    fn default() -> Self {
        Self { exclusive: true, dsp: DspSettings::default(), start_at: 0.0, start_paused: false, fades: true, native_dsd: false, bit_perfect_mode: false, crossfade: None, no_output: false }
    }
}

/// The end of the track before, still to sound under the start of the one that plays: what is
/// left of a crossfade when its playback has to be started anew.
#[derive(Clone)]
pub struct CrossfadeRest {
    before: Arc<Track>,
    /// The overlap, as in [`Slots`]: its first frame in the track before, and its length.
    from: usize,
    len: usize,
}

impl std::fmt::Debug for CrossfadeRest {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("CrossfadeRest").field("from", &self.from).field("len", &self.len).finish_non_exhaustive()
    }
}

/// What actually happens to the signal on its way to the DAC — shown to the user so
/// "bit-perfect" is a verifiable claim, not a badge.
#[derive(Debug, Clone)]
pub struct SignalPath {
    /// The source's channels: "Stereo", "5.1"…
    pub layout: String,
    /// The source is folded down to fewer speakers on the way.
    pub downmix: Option<Downmix>,
    pub source_rate: u32,
    /// The source's bit depth as stored (32 for a float file too).
    pub source_bits: Option<u32>,
    /// PCM with more than 24 significant bits whose samples don't reach the device whole: the
    /// lowest bits are cut (a 32-bit integer or 64-bit float source, in its f32 samples) or
    /// rounded off (a 32-bit float source finer than the integer output or DAC it goes to).
    /// See `fits_bits` and [`Track::significant_bits`]; like `bit_perfect`, it can settle
    /// after the start ([`now`](Self::now) has it as it is).
    pub source_truncated: bool,
    /// A float source (32 or 64 bits): when cut, its samples are rounded to a grid, not
    /// shorn of a byte, and what is lost lies far below hearing.
    pub source_float: bool,
    /// The fewest significant bits a step on the way holds (see [`kept_bits`]): what a cut
    /// source is cut to. None where no step is known to narrow it.
    pub source_kept_bits: Option<u32>,
    pub device_rate: f64,
    pub physical: Option<StreamFormat>,
    /// We write integers straight to the device (no float→int step in the OS).
    pub integer_mode: bool,
    pub exclusive: bool,
    pub transport: Transport,
    /// Sample rate converted on the way (upsampling, or a DAC that can't do the source rate).
    pub resampled: bool,
    /// The long upsampling filter, when it runs for this playback (see
    /// [`crate::dsp::long_filter`]): its kind and its length as built. None = the standard one.
    pub upsample_filter: Option<FilterSpec>,
    /// Name of the EQ preset applied, if any.
    pub eq: Option<String>,
    /// The EQ runs in linear phase.
    pub eq_linear: bool,
    /// Name of the impulse response convolved with, if any.
    pub convolution: Option<String>,
    pub crossfeed: Option<CrossfeedLevel>,
    /// The source is MP3/AAC/Vorbis/Opus.
    pub source_lossy: bool,
    /// What the source is where its file's type doesn't say it ([`Track::format`]).
    pub source_format: Option<&'static str>,
    /// What the lossy enhancers do to this track (None = nothing).
    pub lossy: Option<LossyPlan>,
    /// The source is DSD: its rate, and whether it goes out as DoP or was converted to PCM.
    pub dsd: Option<DsdSource>,
    /// PCM encoded to DSD on the way and sent as DoP: the rate and modulator it runs with.
    /// None when it isn't, also where it was asked for and the device couldn't take it.
    pub dsd_out: Option<DsdOut>,
    /// The DSD wire goes to the DAC natively, not as DoP (a USB DAC on our own driver).
    pub native: Option<NativeWire>,
    /// The gain this track plays at (volume levelling, peak headroom), when one applies.
    pub level: Option<Level>,
    pub bit_perfect: bool,
    /// Android: the track plays at its own rate through Android's output (see
    /// [`crate::native_rate`]), confirmed by Android or kept on trust. Never bit-perfect or
    /// exclusive: what the firmware does after Android the app can't see. None elsewhere.
    pub native_rate: Option<crate::native_rate::NativeRate>,
    /// The sample format we write (for a following track's bit-perfect check).
    out: OutFormat,
    /// Bit-perfect apart from the source's bit depth (rate, access, transport, no processing).
    pcm_clean: bool,
    /// This playback applies each track's level.
    leveled: bool,
}

/// A DSD wire sent natively: how its bits are laid out and the rate they run at, which give the
/// physical stream ([`crate::usb_audio::dsd::report::wire_line`]).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct NativeWire {
    pub layout: crate::usb_audio::dsd::DsdLayout,
    pub dsd: crate::usb_audio::dsd::DsdRate,
    /// Our own test or the listener's check confirmed the layout on this DAC: only then is it
    /// called bit-perfect.
    pub confirmed: bool,
    /// The path's bit-perfect verdict once the layout is confirmed (see [`SignalPath::confirm_native`]).
    pub perfect: bool,
}

/// A multichannel source folded down to the speakers the device has.
#[derive(Debug, Clone, PartialEq)]
pub struct Downmix {
    /// "Stereo", "5.1"…
    pub to: String,
    /// Overall level change that keeps the mix from clipping, in dB.
    pub gain_db: f64,
}

impl SignalPath {
    /// The listener confirmed the native layout this path sends while it plays: it is
    /// bit-perfect now where it would have been had it been confirmed at the start. False when
    /// there was nothing to change.
    pub fn confirm_native(&mut self) -> bool {
        match self.native.as_mut() {
            Some(n) if !n.confirmed => {
                n.confirmed = true;
                self.bit_perfect = n.perfect;
                true
            }
            _ => false,
        }
    }

    /// The path for `track` joining on after the current one (same device setup, same
    /// processing — see `Playback::queue_next`): only what depends on the source changes.
    pub fn for_next(&self, track: &Track) -> SignalPath {
        let (bit_perfect, source_truncated) = self.now(track);
        SignalPath {
            source_bits: track.bits_per_sample,
            source_truncated,
            source_float: track.float,
            source_kept_bits: kept_bits(track, self.physical, self.out),
            source_lossy: track.lossy,
            source_format: track.format,
            dsd: track.dsd,
            level: self.level_of(track),
            bit_perfect,
            ..self.clone()
        }
    }

    /// `bit_perfect` and `source_truncated` for `track` on this path as decoding has found it
    /// so far: a 32-bit file's significant bits can settle after the start (see
    /// [`Track::significant_bits`]). For the track this path was made for, or one following.
    pub fn now(&self, track: &Track) -> (bool, bool) {
        if track.is_dop() {
            return (self.bit_perfect, false);
        }
        let (fits, truncated) = fits_bits(track, self.physical, self.out);
        (self.pcm_clean && fits, truncated)
    }

    /// The level `track` plays at on this path, when this playback applies levels: as it is
    /// now, for a level that follows the track's measurement and settles after the start.
    pub fn level_of(&self, track: &Track) -> Option<Level> {
        if self.leveled { track.level() } else { None }
    }
}

pub fn format_rates(rates: &[RateRange]) -> String {
    rates
        .iter()
        .map(|r| {
            if (r.max - r.min).abs() < 0.5 {
                format!("{}", r.min / 1000.0)
            } else {
                format!("{}–{}", r.min / 1000.0, r.max / 1000.0)
            }
        })
        .collect::<Vec<_>>()
        .join(", ")
        + " kHz"
}

// ---------------------------------------------------------------------------------------------
// Sample formats
// ---------------------------------------------------------------------------------------------

/// Sample layout of one device buffer.
///
/// Usually float32 on macOS, but a hogged USB DAC may expose its integer format directly
/// ("integer mode"); WASAPI exclusive mode is always the DAC's own integer format.
#[derive(Debug, Clone, Copy, PartialEq)]
#[cfg_attr(target_os = "ios", allow(dead_code))] // iOS writes float only
pub(crate) enum OutFormat {
    F32,
    I16,
    I24Packed,
    /// 4-byte container; `bits` = full-scale width of the value (32 when aligned high).
    I32 { bits: u32 },
}

impl OutFormat {
    pub(crate) fn bytes(self) -> usize {
        match self {
            Self::F32 | Self::I32 { .. } => 4,
            Self::I16 => 2,
            Self::I24Packed => 3,
        }
    }

    /// Significant bits the format carries (float32: its 24-bit mantissa).
    pub(crate) fn bits(self) -> u32 {
        match self {
            Self::I16 => 16,
            Self::I24Packed | Self::F32 => 24,
            Self::I32 { bits } => bits,
        }
    }

    /// Write one sample. f32 → int scaling is by a power of two, so a 16/24-bit source comes
    /// out as exactly its original integer (16-bit lands as `x << 8` in a 24-bit slot).
    #[inline(always)]
    pub(crate) fn write(self, out: &mut [u8], s: f32) {
        fn to_int(s: f32, bits: u32) -> i32 {
            let full = (1i64 << (bits - 1)) as f64;
            ((s as f64 * full).round() as i64).clamp(-(full as i64), full as i64 - 1) as i32
        }
        match self {
            Self::F32 => out.copy_from_slice(&s.to_le_bytes()),
            Self::I16 => out.copy_from_slice(&(to_int(s, 16) as i16).to_le_bytes()),
            Self::I24Packed => out.copy_from_slice(&to_int(s, 24).to_le_bytes()[..3]),
            Self::I32 { bits } => out.copy_from_slice(&to_int(s, bits).to_le_bytes()),
        }
    }

    /// Can carry a DoP word untouched (24 significant bits or more, no rescaling).
    #[cfg_attr(any(target_os = "ios", target_os = "android"), allow(dead_code))]
    pub(crate) fn carries_dop(self) -> bool {
        matches!(self, Self::F32 | Self::I24Packed | Self::I32 { bits: 24 | 32 })
    }

    /// Write one 24-bit DoP word (marker in bits 23..16, DSD in 15..0), MSB-aligned the way
    /// the format expects. F32 is exact too: a 24-bit integer / 2^23 is representable, and
    /// the OS's float→int step on a ≥24-bit integer DAC multiplies it straight back.
    #[inline(always)]
    pub(crate) fn write_dop(self, out: &mut [u8], word: u32) {
        let signed = ((word << 8) as i32) >> 8; // sign-extend 24 → 32
        match self {
            Self::I24Packed => out.copy_from_slice(&word.to_le_bytes()[..3]),
            Self::I32 { bits: 32 } => out.copy_from_slice(&(word << 8).to_le_bytes()),
            Self::I32 { .. } => out.copy_from_slice(&signed.to_le_bytes()),
            Self::F32 => out.copy_from_slice(&(signed as f32 / 8_388_608.0).to_le_bytes()),
            Self::I16 => out.fill(0),
        }
    }
}

/// One device buffer handed to [`Shared::render`]: interleaved frames of `channels` samples.
pub(crate) struct OutBuf<'a> {
    pub data: &'a mut [u8],
    pub channels: usize,
    pub format: OutFormat,
}

/// Where a native DSD callback writes: one USB transfer's bytes, through the stream's packer,
/// which holds `payloads` frames of DSD (each a 16-bit payload per channel, as in DoP).
struct NativeOut<'a> {
    data: &'a mut [u8],
    packer: &'a mut crate::usb_audio::dsd::NativePacker,
    payloads: usize,
}

// ---------------------------------------------------------------------------------------------
// Planning a playback
// ---------------------------------------------------------------------------------------------

/// The decisions every backend makes the same way before touching the device.
pub(crate) struct Plan {
    /// Device rate to ask for.
    pub target: f64,
    pub start_frame: usize,
    pub lossy: Option<LossyPlan>,
    pub resampled: bool,
    /// Audio goes through the render thread (resampling, DSP or lossy enhancers).
    pub processing: bool,
    /// The wire carries DoP: a DSD track's own bits sent straight, or PCM encoded (`encode`).
    /// The device must run at `target` in a format that carries the words untouched.
    pub dop: bool,
    /// PCM is encoded to DSD on the render thread (after the whole chain and the EQ) and the
    /// words go out as DoP. A DSD track played straight is `dop` with this None.
    pub encode: Option<DsdOut>,
    /// How the track's channels reach the device's (straight, or folded down).
    pub route: Route,
}

/// The device couldn't take DoP for `dsd_hz` (its wire rate is `dsd_hz / 16`): what a backend
/// returns when the format it got can't carry the words, or the rate isn't the one planned.
pub(crate) fn dop_error(device_name: &str, dsd_hz: u32) -> anyhow::Error {
    crate::UserError::DopRefused {
        device: device_name.trim().to_string(),
        dsd: crate::dsd::dsd_name(dsd_hz),
        khz: dsd_hz as f64 / 16.0 / 1000.0,
    }
    .into()
}

/// The DSD rate that would go over the wire as DoP for `track`: its own when it is a DSD
/// track sent straight, else the rate PCM is to be encoded at, if that is asked for. What a
/// backend checks the device's DoP support against, before planning.
pub(crate) fn wire_dsd_rate(track: &Track, opts: &PlayOptions) -> Option<u32> {
    if track.is_dop() {
        Some(track.dsd.map_or(track.sample_rate * 16, |d| d.rate))
    } else {
        opts.dsp.dsd_out.map(|o| o.rate.hz())
    }
}

/// The settings as this playback runs them: `dsd_out` is what the plan decided (`encode`),
/// whatever was asked for. Everything after `plan` goes by these, so a playback that couldn't
/// encode is exactly the one planned without it.
fn effective(dsp: &DspSettings, encode: Option<DsdOut>) -> Cow<'_, DspSettings> {
    if dsp.dsd_out == encode {
        Cow::Borrowed(dsp)
    } else {
        Cow::Owned(DspSettings { dsd_out: encode, ..dsp.clone() })
    }
}

/// `rates`: what the device can run at. `dop_ok`: the device could carry this DoP track.
/// `speakers`: what each device channel feeds (see [`crate::channels`]).
pub(crate) fn plan(track: &Track, opts: &PlayOptions, rates: &[RateRange], device_name: &str, dop_ok: bool, speakers: &[Speaker]) -> Result<Plan> {
    let src_hz = track.sample_rate as f64;
    let route = Route::new(&track.layout, speakers);
    // DoP: the DSD bits must reach the DAC exactly, so no processing, no rate change and no
    // folding channels together.
    let dop = track.is_dop();
    let dsd_hz = wire_dsd_rate(track, opts).unwrap_or(0);
    if dop && (!opts.exclusive || !dop_ok || !route.is_direct()) {
        return Err(dop_error(device_name, dsd_hz));
    }
    // PCM encoded to DSD: only with the device to ourselves and able to carry DoP at the wire
    // rate (`dop_ok` is for that rate: see `wire_dsd_rate`). Otherwise the playback is planned
    // exactly as if it weren't asked for, without an error: the app says why, and the signal
    // path shows what plays. A DSD track sent straight ignores it.
    let encode = opts.dsp.dsd_out.filter(|out| {
        let wire = out.rate.wire_rate();
        !dop && opts.exclusive
            && dop_ok
            && rates.iter().any(|r| r.contains(wire as f64))
            && crate::dsp::resample::phases(track.sample_rate, wire) <= crate::dsp::resample::MAX_PHASES
    });
    let dsp = effective(&opts.dsp, encode);
    let mut target = match choose_device_rate(track.sample_rate, rates) {
        RateDecision::BitPerfect(hz) | RateDecision::Resample { device_hz: hz } => hz,
        RateDecision::Unsupported => bail!(crate::UserError::NoRates { device: device_name.trim().to_string() }),
    };
    if let Upsample::UpTo(max_hz) = dsp.upsample {
        if !dop {
            target = upsample_target(track.sample_rate, rates, max_hz);
        }
    }
    // The DSD bits go out at their own rate or not at all: the backends check the device got
    // `target`, so it must be that rate.
    if dop && (target - src_hz).abs() >= 0.5 {
        return Err(dop_error(device_name, dsd_hz));
    }
    if let Some(out) = encode {
        // The chain always upsamples to the wire rate, whatever "upsample to" says.
        target = out.rate.wire_rate() as f64;
    }
    let start_frame = ((opts.start_at.max(0.0) * src_hz) as usize).min(track.frames());
    // A progressively decoded track: give the decoder a head start (local files get there
    // in milliseconds; a stream may take a moment — then playback opens on buffering).
    track.wait_for(start_frame + track.sample_rate as usize / 2, Duration::from_secs(3));
    // Lossy enhancers measure the whole track (true peak, codec cutoff). A local MP3
    // decodes in well under a second; a stream gets the safe defaults instead.
    if track.lossy && opts.dsp.lossy.any() {
        track.wait_for(usize::MAX, Duration::from_millis(1500));
    }
    let lossy = crate::dsp::lossy::plan(track, &opts.dsp.lossy);
    let resampled = (target - src_hz).abs() >= 0.5;
    let processing = encode.is_some() || (!dop && (resampled || dsp.is_active() || lossy.is_some()));
    if resampled && crate::dsp::resample::phases(track.sample_rate, target as u32) > crate::dsp::resample::MAX_PHASES {
        bail!(crate::UserError::Resample { from: track.sample_rate, to: target as u32 });
    }
    Ok(Plan { target, start_frame, lossy, resampled, processing, dop: dop || encode.is_some(), encode, route })
}

/// The render thread feeds the output's ring: when it falls behind, the sound drops out. On
/// Android give it the audio priority (nice −16, THREAD_PRIORITY_AUDIO: just under the output
/// thread's own), so other work in the app doesn't push it aside.
///
/// This does not keep heavy processing alive with the screen off. Measured on a Snapdragon
/// 7s Gen 3: PCM to DSD256 takes 0.54 of the fastest core with the screen on; with it off the
/// governor stops raising that core's frequency for us, DSD128 alone then takes 0.68, and
/// the app steps DSD256 down. Keeping the thread on the fast cores (sched_setaffinity) was
/// tried and changes nothing: the cores are free, just slow. For that the render loop opens a
/// performance hint session for this thread (see perf_hint.rs).
#[cfg(target_os = "android")]
fn audio_priority() {
    // SAFETY: a plain syscall on the calling thread.
    if unsafe { libc::setpriority(libc::PRIO_PROCESS as _, libc::gettid() as _, -16) } != 0 {
        log::warn!("render thread: couldn't raise its priority");
    }
}

#[cfg(not(target_os = "android"))]
fn audio_priority() {}

#[cfg(test)]
thread_local! {
    /// Tests, for the playbacks this thread starts: whether a render helper may start, and
    /// how long it sleeps before each job (a slow core).
    static TEST_SPLIT: std::cell::Cell<(bool, Duration)> = const { std::cell::Cell::new((true, Duration::ZERO)) };
}

/// The render thread's helper (see render_helper.rs), where there are two cores to share the
/// work; None: the render thread does it all, as it would without one.
fn start_helper() -> Option<Helper> {
    if std::thread::available_parallelism().map_or(1, |n| n.get()) < 2 {
        return None;
    }
    #[cfg(test)]
    let started = match TEST_SPLIT.with(|t| t.get()) {
        (false, _) => return None,
        (true, delay) => Helper::start_slowed(audio_priority, delay),
    };
    #[cfg(not(test))]
    let started = Helper::start(audio_priority);
    started.map_err(|e| log::warn!("render helper: not started ({e}); the render thread does it all")).ok()
}

/// Whether `track`'s samples reach the device as they are (going by their significant bits,
/// see [`Track::significant_bits`]), and whether a source with more than 24 of them loses
/// some on the way.
///
/// Three steps must each hold the significant bits:
/// - our f32 samples: 24 bits of an integer source (a 32-bit integer's low byte or a 64-bit
///   float's extra precision is cut there, whatever the output); a 32-bit float source as it
///   is, however fine (its f32 samples are the file's own);
/// - what we write: an integer format its width; float, any f32 sample;
/// - the device: an integer DAC its physical width (the OS turns float into it); a float
///   one, any f32 sample.
///
/// So a 32-bit float source on the 24-bit grid plays like 24-bit audio, one on the 32-bit
/// grid is whole on a true 32-bit integer path too, and a finer one only where it stays
/// float all the way. Truncated: more than 24 significant bits, and one step known to drop
/// some (the device's format unknown counts as not known to).
fn fits_bits(track: &Track, physical: Option<StreamFormat>, out: OutFormat) -> (bool, bool) {
    let Some(bits) = track.significant_bits() else { return (false, false) };
    let held = track.float32() || bits <= 24;
    let written = out == OutFormat::F32 || out.bits() >= bits;
    let device = physical.map(|p| p.float || p.bits >= bits);
    let fits = held && written && device == Some(true);
    let truncated = track.dsd.is_none() && bits > 24 && !(held && written && device != Some(false));
    (fits, truncated)
}

/// The fewest significant bits one of `fits_bits`'s three steps holds for `track`: our f32
/// samples 24 (none for a 32-bit float source, whose f32 samples are its own), an integer
/// output its width, an integer DAC its physical width (a float output or DAC, or one whose
/// format is unknown, narrows nothing). None for DSD, and where no step narrows.
fn kept_bits(track: &Track, physical: Option<StreamFormat>, out: OutFormat) -> Option<u32> {
    if track.dsd.is_some() {
        return None;
    }
    let held = (!track.float32()).then_some(24);
    let written = (out != OutFormat::F32).then(|| out.bits());
    let device = physical.filter(|p| !p.float).map(|p| p.bits);
    [held, written, device].into_iter().flatten().min()
}

/// Fill in the signal path from what the backend actually got from the device.
pub(crate) fn signal_path(
    track: &Track,
    opts: &PlayOptions,
    plan: &Plan,
    device_rate: f64,
    physical: Option<StreamFormat>,
    out: OutFormat,
    exclusive: bool,
    transport: Transport,
) -> SignalPath {
    let src_hz = track.sample_rate as f64;
    let dsp = effective(&opts.dsp, plan.encode);
    // (Never for a DSD track sent straight: its bits can't be scaled. PCM encoded to DSD is
    // levelled ahead of the encoder.)
    let leveled = plan.processing && opts.dsp.levels();
    let pcm_clean = !plan.processing
        && (device_rate - src_hz).abs() < 0.5
        && exclusive
        && transport.can_be_bit_perfect()
        && plan.route.is_direct();
    let (bits_ok, source_truncated) = fits_bits(track, physical, out);
    let mut path = SignalPath {
        layout: crate::channels::name(&track.layout),
        downmix: plan.route.folds().then(|| Downmix {
            to: crate::channels::name(&plan.route.program_layout),
            gain_db: plan.route.gain_db,
        }),
        source_rate: track.sample_rate,
        source_bits: track.bits_per_sample,
        source_truncated,
        source_float: track.float,
        source_kept_bits: kept_bits(track, physical, out),
        device_rate,
        physical,
        integer_mode: out != OutFormat::F32,
        exclusive,
        transport,
        resampled: plan.resampled,
        // As the chain decides it, from the rate the device actually runs at.
        upsample_filter: if plan.processing { crate::dsp::long_filter(&dsp, track.sample_rate, device_rate.round() as u32) } else { None },
        eq: opts.dsp.eq.as_ref().map(|p| p.name.clone()),
        eq_linear: opts.dsp.eq.as_ref().is_some_and(|p| p.phase == Phase::Linear),
        convolution: opts.dsp.convolution.as_ref().map(|c| c.0.name.clone()),
        crossfeed: opts.dsp.crossfeed,
        source_lossy: track.lossy,
        source_format: track.format,
        lossy: plan.lossy,
        dsd: track.dsd,
        dsd_out: plan.encode,
        native: None,
        level: None,
        // DoP gets this far only with the exact rate, a ≥24-bit integer format and exclusive
        // access (the backend checked). Only a DSD track's own bits are bit-perfect: PCM
        // encoded to DSD is a new signal.
        bit_perfect: (plan.dop && plan.encode.is_none() && track.is_dop() && transport.can_be_bit_perfect()) || pcm_clean && bits_ok,
        // (The Android backend sets it on its native-rate path.)
        native_rate: None,
        out,
        pcm_clean,
        leveled,
    };
    path.level = path.level_of(track);
    path
}

// ---------------------------------------------------------------------------------------------
// Playback state shared with the realtime callback
// ---------------------------------------------------------------------------------------------

const NO_SEEK: usize = usize::MAX;
const NO_BOUNDARY: u64 = u64::MAX;
/// How fast a track's gain may come up while it plays (a level that settles after the start,
/// settings changed): slow enough not to be heard as a jump. A gain that falls does so at once
/// (within a block), since the audio it falls for is about to play.
const LEVEL_RISE_DB_PER_SEC: f64 = 6.0;
/// Callback scratch, in frames (CoreAudio's and WASAPI's buffers are far below). A bigger
/// request is served in pieces of this size.
pub(crate) const MAX_CALLBACK_FRAMES: usize = 16_384;

/// Which tracks play, for gapless playback: the one the source side reads, the one queued to
/// follow it, and the one being heard. The pointers are borrowed from `Playback::tracks`,
/// which keeps every track any of them names alive; only the control side frees tracks.
///
/// A track moves `next` → `cur` (by the side that reads the source: the callback on the
/// direct path, the render thread when processing), and `cur` → `heard` (by the callback,
/// when the track's first sample reaches the device). Each move stores the new slot before
/// clearing the old one, so a track the audio side may touch is always in one of them.
struct Slots {
    cur: AtomicPtr<Track>,
    next: AtomicPtr<Track>,
    heard: AtomicPtr<Track>,
    /// Bumped each time `heard` moves on to a following track.
    switches: AtomicU64,
    /// A seek: the frame, and the track it is for (ignored if that track no longer plays).
    seek_req: AtomicUsize,
    seek_track: AtomicPtr<Track>,
    /// A track to carry on with in place of the one playing, at the same position (see
    /// `Playback::swap`). Taken by the side that reads the source, which moves it to `cur`
    /// and `heard`.
    swap: AtomicPtr<Track>,
    /// How many frames the track in `next` is to overlap the end of `cur` by (see
    /// [`Playback::queue_next_crossfading`]); 0 = it joins on gapless. Set before `next`.
    next_overlap: AtomicUsize,
    /// A crossfade under way: the track that went before `cur`, whose last `xf_len` frames,
    /// from `xf_from`, sound under the first `xf_len` frames of `cur`, fading out as `cur`
    /// fades in. Moved here from `cur` (before `cur` moves on) by the side that reads the
    /// source, which also clears it once the overlap is through, or at a seek or a swap.
    /// `xf_from` and `xf_len` are stored before it, and are read only by that side.
    fading: AtomicPtr<Track>,
    xf_from: AtomicUsize,
    xf_len: AtomicUsize,
}

fn ptr(t: &Arc<Track>) -> *mut Track {
    Arc::as_ptr(t) as *mut Track
}

/// The end of the track before, under the start of the one now read (see `Slots::fading`).
struct Tail<'a> {
    track: &'a Track,
    from: usize,
    len: usize,
}

impl<'a> Tail<'a> {
    /// The crossfade under way, if there is one. Only the side that reads the source calls
    /// this: the one that set it up.
    #[inline(always)]
    fn load(slots: &'a Slots) -> Option<Tail<'a>> {
        let p = slots.fading.load(Ordering::Acquire);
        if p.is_null() {
            return None;
        }
        // SAFETY: a track in a slot is owned by the Playback (see `Slots`).
        let track = unsafe { &*p };
        Some(Tail { track, from: slots.xf_from.load(Ordering::Relaxed), len: slots.xf_len.load(Ordering::Relaxed) })
    }
}

/// How many frames `next` can overlap the end of `out` by, of the `want` asked for: none
/// unless `out` has decoded to its end (so where the overlap starts is known) and `next` has
/// that much decoded already; never more than half of either track.
#[inline(always)]
fn overlap_for(out: &Track, next: &Track, want: usize) -> usize {
    if want == 0 || !out.is_complete() {
        return 0;
    }
    let half_next = if next.is_complete() { next.frames() / 2 } else { usize::MAX };
    let n = want.min(out.frames() / 2).min(half_next);
    if next.ready_frames() < n { 0 } else { n }
}

/// The gains `pos` frames into an overlap of `len`: (the track going out, the one coming in).
/// Equal power — a quarter of a cosine and of a sine — so two unrelated pieces of music keep
/// their loudness through the middle instead of dipping.
#[inline(always)]
fn crossfade_gains(pos: usize, len: usize) -> (f32, f32) {
    let t = (pos as f32 + 0.5) / len as f32 * std::f32::consts::FRAC_PI_2;
    (t.cos(), t.sin())
}

/// Whether `next` can follow `prev` in one playback without a break, or cross into it: the
/// device keeps its rate and format, and the processing treats it the same way
/// (`lossy_enhancers`: see [`Shared::lossy_enhancers`]).
fn joins(prev: &Track, next: &Track, lossy_enhancers: bool) -> bool {
    prev.sample_rate == next.sample_rate
        && prev.channels == next.channels
        && prev.layout == next.layout
        && prev.is_dop() == next.is_dop()
        && !(lossy_enhancers && (prev.lossy || next.lossy))
}

/// Frame `frame` of `track` for `device_channel`, with the end of the track before under it
/// while a crossfade is under way.
#[inline(always)]
fn heard_sample(track: &Track, tail: Option<&Tail<'_>>, route: &Route, frame: usize, device_channel: usize) -> f32 {
    let s = track_sample(track, route, frame, device_channel);
    match tail {
        Some(t) if frame < t.len => {
            let (out, inn) = crossfade_gains(frame, t.len);
            s * inn + track_sample(t.track, route, t.from + frame, device_channel) * out
        }
        _ => s,
    }
}

/// State shared with the realtime thread. Only atomics and immutable data: the callback
/// never locks, allocates, or blocks.
/// [`Shared::native_state`]: a native playback with music still to go out, and one done.
const NATIVE_PLAYING: u8 = 1;
const NATIVE_DONE: u8 = 2;

pub(crate) struct Shared {
    slots: Arc<Slots>,
    /// Direct mode: next frame of `slots.cur` to play.
    pos: AtomicUsize,
    paused: AtomicBool,
    finished: AtomicBool,
    /// A native DSD playback ([`NATIVE_PLAYING`], [`NATIVE_DONE`]; 0 for any other): one
    /// isn't finished until its last music has left the packer too (a one-byte layout whose
    /// transfer ended inside a payload keeps a byte of it for the next transfer).
    native_state: AtomicU8,
    /// Present when processing is on: audio comes from the render thread instead of `track`.
    ring: Option<Arc<RingState>>,
    /// Peak |sample| per output channel (L, R) since the UI last read it, as f32 bits.
    /// Non-negative f32 bit patterns order like u32, so `fetch_max` works on them directly.
    meter: [AtomicU32; 2],
    /// The track is raw DSD: the callback packs it as DoP, straight from the track. (False
    /// when PCM is encoded: those words come through the ring, see `RingState::dop_words`.)
    dop: bool,
    /// Track channels → device channels.
    route: Route,
    /// Callback-only: marker of the next DoP frame (false = 0x05, true = 0xFA). Runs on across
    /// callbacks, pauses, seeks, dropouts and tracks — a break in the alternation makes the
    /// DAC drop out of DSD.
    dop_phase: AtomicBool,
    /// The lossy enhancers are on: they measure each track, so no track may follow another
    /// in the same chain when either is lossy.
    lossy_enhancers: bool,
    /// Length of a fade in device frames (see [`PlayOptions::fades`]); 0 = no fades now.
    /// Set from the control side (`Playback::set_fades`), read by the callback.
    fade_len: AtomicU32,
    /// What `fade_len` is with fades on; 0 = this playback never fades (DoP: the DSD bits
    /// can't be scaled, and the DAC mutes by itself; PCM encoded to DSD fades in ahead of the
    /// encoder instead, see `Encode`).
    fade_max: u32,
    /// Where the fade stands: 0 (silent) ..= `fade_len` (full level). Written by the callback
    /// only.
    fade: AtomicU32,
    /// Sound is going out (written by the callback only). Only then is there something to
    /// fade out: a playback that starts paused, or is still waiting for its first audio,
    /// has made no sound yet.
    sounding: AtomicBool,
    /// The software volume: the gain asked for, as f32 bits (see [`SoftVolume`]). 1.0 unless
    /// someone set it: then the callback scales the samples it writes, on either path, after
    /// everything else (the EQ, the clamp, the fades). Stays 1.0 on a playback that can't be
    /// scaled (`volume_step` 0).
    volume: Arc<AtomicU32>,
    /// Where the gain stands, as f32 bits: it follows `volume` a step a frame. Written by the
    /// callback only (and by [`Playback::start_at_volume`], before there is one).
    volume_now: AtomicU32,
    /// How far the gain moves per device frame (see [`VOLUME_RAMP_SECS`]); 0 = this playback
    /// has no software volume (DoP: the words are DSD bits, not samples).
    volume_step: f32,
}

/// How long a fade takes.
const FADE_SECS: f64 = 0.010;

/// Where the fade stands at the end of a callback. With fades on, where the callback left it.
/// With fades off it follows the sound instead — full while it plays, down once it has
/// stopped — so that turning fades on in the middle of things neither dips what is playing
/// nor replays a tail of what was cut.
#[inline(always)]
fn settled(level: u32, fade_len: u32, fade_max: u32, was_sounding: bool, sounding: bool) -> u32 {
    if fade_len > 0 {
        level
    } else if sounding {
        fade_max
    } else if was_sounding {
        0
    } else {
        level
    }
}

/// The gain `pos` frames into a fade of `len`: half a cosine, so it starts and ends without a
/// corner. Exactly 1.0 at the end (and a sample times 1.0 is that sample, bit for bit).
#[inline(always)]
fn fade_gain(pos: u32, len: u32) -> f32 {
    if pos >= len {
        return 1.0;
    }
    0.5 - 0.5 * (std::f32::consts::PI * pos as f32 / len as f32).cos()
}

/// How long the software volume takes from silence to full level, or back. A change glides at
/// that rate rather than jumping, so it makes no click: one step of a volume key (2 %, about
/// 1.2 dB) is over in a millisecond or two, the slider thrown across its whole range in this.
const VOLUME_RAMP_SECS: f64 = 0.020;

/// The software volume of a playback (see [`Playback::volume`]): the gain asked for, shared
/// with whoever sets it while the playback runs. 1.0 is full level, where the callback
/// multiplies nothing and the samples go out as they are.
#[derive(Debug, Clone)]
pub struct SoftVolume(Arc<AtomicU32>);

impl SoftVolume {
    /// Go to `gain` (0.0 = silence ..= 1.0 = full level; anything else is brought into that
    /// range), gliding there from where the level stands (see [`VOLUME_RAMP_SECS`]).
    pub fn set(&self, gain: f32) {
        // (Not `clamp`: that would let a NaN through.)
        let gain = if gain >= 0.0 { gain.min(1.0) } else { 0.0 };
        self.0.store(gain.to_bits(), Ordering::Relaxed);
    }

    /// The gain asked for.
    pub fn gain(&self) -> f32 {
        f32::from_bits(self.0.load(Ordering::Relaxed))
    }
}

/// The software volume over one callback: the gain the callback before left off at, the one
/// asked for, and how far it may move per frame.
#[derive(Debug, Clone, Copy)]
struct Gain {
    from: f32,
    to: f32,
    step: f32,
}

impl Gain {
    /// Full level and staying there: nothing is multiplied.
    #[inline(always)]
    fn is_unity(self) -> bool {
        self.from == 1.0 && self.to == 1.0
    }

    /// The gain of frame `i` of the callback: one more step towards the one asked for with
    /// every frame, and exactly that one once it is reached.
    #[inline(always)]
    fn at(self, i: usize) -> f32 {
        let moved = self.step * (i + 1) as f32;
        if self.from < self.to { (self.from + moved).min(self.to) } else { (self.from - moved).max(self.to) }
    }
}

/// Hand-off between the render thread (producer) and the callback (consumer).
struct RingState {
    /// Processed samples at the device rate, program channels interleaved. When `dop_words`,
    /// DoP payloads instead: each 16-bit word the encoder made, as its numeric value (0..=65535
    /// is exact in f32; the callback takes it back with `as u16`).
    ring: Ring,
    /// The ring carries DSD words, not PCM (see [`Plan::encode`]): the render thread has run
    /// the EQ, the clamp, the fade-in and the encoder; the callback only packs the words as
    /// DoP, under the next markers.
    dop_words: bool,
    channels: usize,
    source_rate: f64,
    device_rate: f64,
    /// Callback-only scratch, preallocated so the callback never allocates.
    scratch: UnsafeCell<Vec<f32>>,
    /// Callback-only: set by a seek flush until the ring is flowing again, so the expected
    /// gap right after a seek isn't counted as a dropout.
    refilling: AtomicBool,
    /// Device frames played since the heard track's `base_frame` (reset on seek and when the
    /// next track starts being heard).
    played: AtomicU64,
    /// Source frame of the heard track where the current stretch of output started.
    base_frame: AtomicUsize,
    /// The render thread moved on to the next track: at this many `played` frames it is
    /// heard (NO_BOUNDARY: no switch pending).
    boundary: AtomicU64,
    /// Seek handshake: render bumps `flush_gen`, the callback discards the ring and echoes it.
    flush_gen: AtomicU64,
    flush_ack: AtomicU64,
    /// The render thread has taken a seek and the callback hasn't echoed it yet: the position
    /// is neither the old one nor the new one meanwhile (see [`Playback::settle_seek`]).
    seeking: AtomicBool,
    render_done: AtomicBool,
    /// The render thread has let the chain's tail out at the end of the last track: nothing
    /// can join on any more (until a seek).
    tail_out: AtomicBool,
    quit: AtomicBool,
    /// Tests: how many times the render thread's loop has gone round.
    #[cfg(test)]
    turns: AtomicU64,
    /// Peak |sample| after processing, as f32 bits (for a clipping indicator). Written by the
    /// side that runs the EQ: the callback, or the render thread when it encodes.
    peak: AtomicU32,
    /// Callbacks that found the ring short while the render thread wasn't finished — each
    /// one is an audible dropout. Should stay 0.
    underruns: AtomicU64,
    /// Render thread is waiting for the decoder (a stream still downloading): silence then is
    /// buffering, not a dropout of ours.
    starved: AtomicBool,
    /// The render thread's processing time over the audio it handled, as f32 bits (see
    /// [`Playback::load`]). With the EQ and the encoder when it encodes, and its waits for
    /// the render helper.
    load: AtomicU32,
    /// The parametric EQ, run by the callback on what it pops from the ring — or, when
    /// `dop_words`, by the render thread ahead of the encoder (and then never by the callback).
    eq: Option<EqStage>,
    /// The render thread's FIR stage (linear-phase EQ, curves, convolution).
    fir: Option<Arc<FirControl>>,
}

// SAFETY: `scratch` is touched only by the callback thread; `eq`'s live half by one thread only
// (see its field); everything else is atomic or `Ring` (itself SPSC-safe: render thread
// produces, callback consumes).
unsafe impl Sync for RingState {}

/// The OS-independent half of a player: shared state plus the render thread.
/// Backends deref their `Player` to this for position, seek, pause and meters.
pub struct Playback {
    /// Boxed: its address is handed to the OS callback and must not move.
    shared: Box<Shared>,
    render: Option<JoinHandle<()>>,
    /// Owns every track the slots point at (and, briefly, ones they no longer do).
    tracks: Mutex<Vec<Arc<Track>>>,
}

impl Playback {
    /// Set up state (and the render thread when `plan.processing`) for a device running at
    /// `device_rate`. Returns once the ring has a head start, so IO can begin right away.
    pub(crate) fn new(track: Arc<Track>, opts: &PlayOptions, plan: &Plan, device_rate: f64) -> Result<Self> {
        let rest = opts.crossfade.as_ref().filter(|r| {
            plan.start_frame < r.len && !track.is_dop() && joins(&r.before, &track, opts.dsp.lossy.any())
        });
        let slots = Arc::new(Slots {
            cur: AtomicPtr::new(ptr(&track)),
            next: AtomicPtr::new(std::ptr::null_mut()),
            heard: AtomicPtr::new(ptr(&track)),
            switches: AtomicU64::new(0),
            seek_req: AtomicUsize::new(NO_SEEK),
            seek_track: AtomicPtr::new(std::ptr::null_mut()),
            swap: AtomicPtr::new(std::ptr::null_mut()),
            next_overlap: AtomicUsize::new(0),
            fading: AtomicPtr::new(rest.map_or(std::ptr::null_mut(), |r| ptr(&r.before))),
            xf_from: AtomicUsize::new(rest.map_or(0, |r| r.from)),
            xf_len: AtomicUsize::new(rest.map_or(0, |r| r.len)),
        });
        // (Before the render thread starts: it reads both.)
        let tracks = Mutex::new(rest.map(|r| r.before.clone()).into_iter().chain([track.clone()]).collect());
        let (ring, render) = if plan.processing {
            // What runs is what the plan decided, not what was asked for (see `effective`).
            let dsp = effective(&opts.dsp, plan.encode);
            // The chain works on the program: the track's channels, or the speakers it is
            // folded down to (so EQ and crossfeed see the stereo pair they were made for).
            let channels = plan.route.program_channels();
            // Check against the rate the device actually settled on — it can differ from the
            // one planned — so the resampler is never built for a ratio it refuses.
            let out_rate = device_rate.round() as u32;
            if out_rate != track.sample_rate
                && crate::dsp::resample::phases(track.sample_rate, out_rate) > crate::dsp::resample::MAX_PHASES
            {
                bail!(crate::UserError::Resample { from: track.sample_rate, to: out_rate });
            }
            // The words are made for one wire rate: the backend has checked the device runs
            // at it, this only guards against a caller that didn't.
            if let Some(out) = plan.encode
                && out_rate != out.rate.wire_rate()
            {
                bail!("DSD{} needs the device at {} Hz, it runs at {out_rate} Hz", out.rate.multiple(), out.rate.wire_rate());
            }
            let fs = out_rate as f64;
            let eq = opts.dsp.eq.as_ref();
            let ir = opts.dsp.convolution.as_ref().map(|c| &*c.0);
            let fir = FirDesigner::new(eq, ir, fs, channels)?.map(|d| {
                let control = FirControl::new(d);
                let first = control.designer.design(eq, opts.dsp.eq_bypass);
                (control, first)
            });
            let rs = Arc::new(RingState {
                // ~0.5 s of audio: enough to ride out scheduling hiccups, short enough that
                // a seek or a settings change is heard promptly.
                ring: Ring::new(((device_rate * 0.5) as usize).max(32_768) * channels),
                dop_words: plan.encode.is_some(),
                channels,
                source_rate: track.sample_rate as f64,
                device_rate,
                scratch: UnsafeCell::new(vec![0.0; MAX_CALLBACK_FRAMES * channels]),
                refilling: AtomicBool::new(true),
                played: AtomicU64::new(0),
                base_frame: AtomicUsize::new(plan.start_frame),
                boundary: AtomicU64::new(NO_BOUNDARY),
                flush_gen: AtomicU64::new(0),
                flush_ack: AtomicU64::new(0),
                seeking: AtomicBool::new(false),
                render_done: AtomicBool::new(false),
                tail_out: AtomicBool::new(false),
                quit: AtomicBool::new(false),
                #[cfg(test)]
                turns: AtomicU64::new(0),
                peak: AtomicU32::new(0),
                underruns: AtomicU64::new(0),
                starved: AtomicBool::new(false),
                load: AtomicU32::new(0),
                eq: eq.map(|e| EqStage::new(e, fs, channels, opts.dsp.eq_bypass)),
                fir: fir.as_ref().map(|(c, _)| c.clone()),
            });
            // PCM to DSD splits its channels between the render thread and a helper (see
            // render_helper.rs), where there are two channels or more and two cores.
            let helper = if plan.encode.is_some() && channels >= 2 { start_helper() } else { None };
            let split = helper.is_some();
            let chain = Chains::new(&dsp, plan.lossy.as_ref(), fir, track.sample_rate, out_rate, channels, split);
            // (The modulator's design is computed here, once per rate and order, before the
            // render thread starts: see `Encoder::new`.)
            let encode = plan.encode.map(|out| {
                let fade_len = if opts.fades { ((device_rate * FADE_SECS) as u32).max(1) } else { 0 };
                // As on the PCM path: a track from its top starts at full level, one picked up
                // in the middle fades in.
                Encode::new(out, channels, split, fade_len, if plan.start_frame == 0 { fade_len } else { 0 })
            });
            let handle = {
                let (slots, rs) = (slots.clone(), rs.clone());
                let start = plan.start_frame;
                let route = plan.route.clone();
                let leveled = opts.dsp.levels();
                std::thread::Builder::new()
                    .name("hifi-render".into())
                    .spawn(move || {
                        audio_priority();
                        render_loop(slots, rs, chain, encode, helper, start, route, leveled)
                    })?
            };
            // Let the ring fill a little before IO starts, so playback doesn't open on silence.
            let deadline = Instant::now() + Duration::from_millis(500);
            while rs.ring.available() < rs.ring.capacity() / 4
                && !rs.render_done.load(Ordering::Acquire)
                && Instant::now() < deadline
            {
                std::thread::sleep(Duration::from_millis(2));
            }
            (Some(rs), Some(handle))
        } else {
            (None, None)
        };
        let fade_max = if plan.dop { 0 } else { ((device_rate * FADE_SECS) as u32).max(1) };
        let shared = Box::new(Shared {
            slots,
            pos: AtomicUsize::new(plan.start_frame),
            paused: AtomicBool::new(opts.start_paused),
            finished: AtomicBool::new(false),
            native_state: AtomicU8::new(0),
            ring,
            meter: [AtomicU32::new(0), AtomicU32::new(0)],
            dop: plan.dop && plan.encode.is_none(),
            route: plan.route.clone(),
            dop_phase: AtomicBool::new(false),
            lossy_enhancers: opts.dsp.lossy.any(),
            fade_len: AtomicU32::new(if opts.fades { fade_max } else { 0 }),
            fade_max,
            // A track from its top starts at full level: its first samples are its own. One
            // picked up in the middle (a seek that reopened the file, new settings) fades in.
            fade: AtomicU32::new(if plan.start_frame == 0 { fade_max } else { 0 }),
            sounding: AtomicBool::new(false),
            volume: Arc::new(AtomicU32::new(1f32.to_bits())),
            volume_now: AtomicU32::new(1f32.to_bits()),
            volume_step: if plan.dop { 0.0 } else { (1.0 / (device_rate * VOLUME_RAMP_SECS).max(1.0)) as f32 },
        });
        Ok(Self { shared, render, tracks })
    }

    /// Stable pointer for an OS callback's user data. Valid until this `Playback` drops;
    /// the backend must stop its callback before that.
    pub(crate) fn shared(&self) -> &Shared {
        &self.shared
    }

    /// Frees tracks no slot names any more, and returns the owned tracks behind the slots
    /// (heard, cur, next), read in an order that never misses a track the audio side holds.
    fn tidy(&self) -> (std::sync::MutexGuard<'_, Vec<Arc<Track>>>, [*mut Track; 3]) {
        let mut tracks = self.tracks.lock().unwrap_or_else(|p| p.into_inner());
        let s = &self.shared.slots;
        // next (or swap) → cur → heard: the order tracks move in, so one moving while we read
        // is seen in its old slot or its new one. A track that starts fading out is put in
        // `fading` before it leaves `cur`, and leaves `heard` (processed path) after it: read
        // after `cur` and before `heard`, it is seen in one of them.
        let swap = s.swap.load(Ordering::Acquire);
        let next = s.next.load(Ordering::Acquire);
        let cur = s.cur.load(Ordering::Acquire);
        let fading = s.fading.load(Ordering::Acquire);
        let heard = s.heard.load(Ordering::Acquire);
        tracks.retain(|t| [swap, next, cur, fading, heard].contains(&ptr(t)));
        (tracks, [heard, cur, next])
    }

    fn owned(tracks: &[Arc<Track>], p: *mut Track) -> Option<Arc<Track>> {
        tracks.iter().find(|t| ptr(t) == p).cloned()
    }

    /// The track being heard now.
    pub fn heard(&self) -> Arc<Track> {
        let (tracks, [heard, ..]) = self.tidy();
        Self::owned(&tracks, heard).expect("the heard track is owned")
    }

    /// The track that will follow the heard one without a break, if one is lined up.
    pub fn upcoming(&self) -> Option<Arc<Track>> {
        let (tracks, [heard, cur, next]) = self.tidy();
        Self::owned(&tracks, if cur != heard { cur } else { next })
    }

    /// Right after a render that moved on to the next track: how many of the frames it
    /// produced already belong to that track (the rest were the previous one's last).
    pub(crate) fn frames_since_switch(&self) -> usize {
        match &self.shared.ring {
            Some(rs) => rs.played.load(Ordering::Relaxed) as usize,
            None => self.shared.pos.load(Ordering::Relaxed),
        }
    }

    /// How many times playback has moved on to a following track by itself.
    pub fn switches(&self) -> u64 {
        self.shared.slots.switches.load(Ordering::Acquire)
    }

    /// Whether `next` can follow `prev` in this playback without a break (see [`joins`]).
    fn can_follow(&self, prev: &Track, next: &Track) -> bool {
        joins(prev, next, self.shared.lossy_enhancers)
    }

    /// Line up `track` to follow the current one without a break (replacing one lined up
    /// before). False when it can't: a different rate, channel count or kind (then let the
    /// current track end and start the next one anew), or it is too late (the current track
    /// has already been handed to the device in full and the one after it is on its way).
    pub fn queue_next(&self, track: Arc<Track>) -> bool {
        self.line_up(track, 0)
    }

    /// [`Playback::queue_next`], with the two tracks overlapping by `secs`: the end of the
    /// current one fades out as `track` fades in, and `track` is what plays (the title, the
    /// position from 0) from the start of the overlap on. The rest of both tracks plays as it
    /// would without (bit for bit on the direct path). Where an overlap can't be made it joins
    /// on gapless instead: DSD sent as DoP (its bits can't be mixed), the current track not
    /// decoded to its end when the overlap is due (a stream still loading), `track` not
    /// decoded that far by then. Never longer than half of either track.
    pub fn queue_next_crossfading(&self, track: Arc<Track>, secs: f64) -> bool {
        let frames = if self.shared.dop || track.is_dop() { 0 } else { (secs.max(0.0) * track.sample_rate as f64) as usize };
        self.line_up(track, frames)
    }

    /// A crossfade is under way: the end of the track before still sounds under this one.
    pub fn crossfading(&self) -> bool {
        !self.shared.slots.fading.load(Ordering::Acquire).is_null()
    }

    /// The crossfade under way, for the playback that is to go on where this one stands (see
    /// [`PlayOptions::crossfade`]). For one whose output was given back: nothing moves on there
    /// any more. (None in the last half second of one on the processed path, where the render
    /// thread is through with it already; next to nothing of the track before is left then.
    /// None too while the track before is still the one heard: that one starts anew, and
    /// crosses over when its end comes.)
    pub fn crossfade_rest(&self) -> Option<CrossfadeRest> {
        let (tracks, [heard, cur, _]) = self.tidy();
        let s = &self.shared.slots;
        let before = Self::owned(&tracks, s.fading.load(Ordering::Acquire)).filter(|_| cur == heard)?;
        Some(CrossfadeRest { before, from: s.xf_from.load(Ordering::Relaxed), len: s.xf_len.load(Ordering::Relaxed) })
    }

    fn line_up(&self, track: Arc<Track>, overlap: usize) -> bool {
        let (mut tracks, [heard, cur, _]) = self.tidy();
        let tail_out = self.shared.ring.as_ref().is_some_and(|rs| rs.tail_out.load(Ordering::Acquire));
        if cur != heard || tail_out || self.is_finished() {
            return false;
        }
        // SAFETY: `cur` is owned by `tracks`, which we hold locked.
        if !self.can_follow(unsafe { &*cur }, &track) {
            return false;
        }
        let p = ptr(&track);
        tracks.push(track);
        // The one it replaces, if still waiting, is freed by the next tidy.
        self.shared.slots.next_overlap.store(overlap, Ordering::Release);
        let next = &self.shared.slots.next;
        next.store(p, Ordering::SeqCst);
        // The render thread may have reached the end meanwhile. It sets `tail_out` and then
        // looks at `next`, we store `next` and then look at `tail_out` (both SeqCst): one of
        // us sees the other. If it is us, take the track back unless it was already taken.
        if self.shared.ring.as_ref().is_some_and(|rs| rs.tail_out.load(Ordering::SeqCst))
            && next.compare_exchange(p, std::ptr::null_mut(), Ordering::AcqRel, Ordering::Relaxed).is_ok()
        {
            return false;
        }
        true
    }

    /// Carry on with `track` in place of the one being heard, from the same position: what
    /// a blind comparison switches with. The old sound fades out and the new one in (see
    /// [`PlayOptions::fades`]), a few milliseconds each — and exactly the same way when
    /// `track` is the one already playing, so that nothing about a switch tells whether the
    /// track changed. False when this playback can't: the two differ in rate or channels (the
    /// device would have to switch), it is DoP (a DSD track, or PCM encoded to DSD: no fade
    /// can follow the modulator), or a following track is already on its way.
    pub fn swap(&self, track: Arc<Track>) -> bool {
        let (mut tracks, [heard, cur, _]) = self.tidy();
        let words = self.shared.ring.as_ref().is_some_and(|rs| rs.dop_words);
        if cur != heard || self.shared.dop || words || track.is_dop() {
            return false;
        }
        // SAFETY: `heard` is owned by `tracks`, which we hold locked.
        let now = unsafe { &*heard };
        if now.sample_rate != track.sample_rate || now.channels != track.channels || now.layout != track.layout {
            return false;
        }
        let p = ptr(&track);
        if !tracks.iter().any(|t| ptr(t) == p) {
            tracks.push(track);
        }
        // (One it replaces, if still waiting, is freed by the next tidy.)
        self.shared.slots.swap.store(p, Ordering::Release);
        self.wake();
        true
    }

    /// Nothing follows the current track any more (the queue changed).
    pub fn clear_next(&self) {
        let _tracks = self.tidy().0;
        self.shared.slots.next.store(std::ptr::null_mut(), Ordering::Release);
    }

    pub fn position_secs(&self) -> f64 {
        let st = &self.shared;
        let (tracks, [heard, ..]) = self.tidy();
        // SAFETY: owned by `tracks`, held locked.
        let t = unsafe { &*heard };
        let pending = st.slots.seek_req.load(Ordering::Acquire);
        let pos = if pending != NO_SEEK && st.slots.seek_track.load(Ordering::Acquire) == heard {
            pending as f64 / t.sample_rate as f64
        } else {
            match &st.ring {
                None => st.pos.load(Ordering::Relaxed) as f64 / t.sample_rate as f64,
                Some(rs) => {
                    rs.base_frame.load(Ordering::Relaxed) as f64 / rs.source_rate
                        + rs.played.load(Ordering::Relaxed) as f64 / rs.device_rate
                }
            }
        };
        let duration = t.duration_secs();
        drop(tracks);
        pos.min(duration)
    }

    pub fn duration_secs(&self) -> f64 {
        self.heard().duration_secs()
    }

    pub fn is_finished(&self) -> bool {
        // (The native state first: it is written after the render that set `finished`.)
        self.shared.native_state.load(Ordering::Acquire) != NATIVE_PLAYING && self.shared.finished.load(Ordering::Relaxed)
    }

    pub fn is_paused(&self) -> bool {
        self.shared.paused.load(Ordering::Relaxed)
    }

    /// Highest |sample| the processing chain has produced (1.0 = full scale), or None on
    /// the bit-perfect path.
    pub fn output_peak(&self) -> Option<f32> {
        self.shared.ring.as_ref().map(|rs| f32::from_bits(rs.peak.load(Ordering::Relaxed)))
    }

    /// Peak level per channel (linear, 0..1) since the last call — for level meters.
    pub fn take_meter(&self) -> [f32; 2] {
        [0, 1].map(|c| f32::from_bits(self.shared.meter[c].swap(0, Ordering::Relaxed)))
    }

    /// Dropouts on the processed path so far (see `RingState::underruns`).
    pub fn underruns(&self) -> u64 {
        self.shared.ring.as_ref().map_or(0, |rs| rs.underruns.load(Ordering::Relaxed))
    }

    /// How full the processed path's buffer is, 0 to 1 (None on the direct path). The render
    /// thread keeps it full while it keeps up, however busy it looks: a processor that slows
    /// its clock to the work at hand shows a high [`Self::load`] with a full buffer. Only a
    /// buffer that drains says the processing really is too slow.
    pub fn buffer_fill(&self) -> Option<f32> {
        self.shared.ring.as_ref().map(|rs| rs.ring.available() as f32 / rs.ring.capacity().max(1) as f32)
    }

    /// How hard the processing works: the render thread's time in the chain over the duration
    /// of the audio it went through, refreshed about once a second of audio. 0.02 = 2% of one
    /// core; 1.0 or more = it can't keep up (dropouts follow once the buffer runs dry). 0 until
    /// the first second is through; None on the direct, unprocessed path.
    ///
    /// When PCM is encoded to DSD and the work is split with the render helper (see
    /// render_helper.rs), the time is still the render thread's from the start of a block to
    /// its end, which takes in its waits for the helper's half: the time the slower of the two
    /// threads kept the block from being done, plus what only the render thread does (the EQ,
    /// the clamp, the fade, the hand-offs). Not the sum of the two threads' work: 1.0 still
    /// means the pair can't keep up, and an even split shows about half of what one thread
    /// would.
    pub fn load(&self) -> Option<f32> {
        self.shared.ring.as_ref().map(|rs| f32::from_bits(rs.load.load(Ordering::Relaxed)))
    }

    pub fn set_paused(&self, paused: bool) {
        self.shared.paused.store(paused, Ordering::Relaxed);
    }

    /// This playback's software volume, for a device with no volume of its own: a gain the
    /// callback applies to the samples as it writes them, last of all. At full level (where
    /// every playback starts) nothing is applied and the path is what it is without one;
    /// below it the samples are scaled, so nothing is bit-perfect any more ([`Self::volume_db`]
    /// says by how much, for the signal path shown). None for a playback whose wire carries
    /// DoP (a DSD track, or PCM encoded to DSD): those words are bits, and can't be scaled.
    ///
    /// The scaled samples are rounded to the device's format as every processed sample is,
    /// without dither: the engine has no dither stage. In a 24- or 32-bit format the rounding
    /// lies far below any DAC's own noise; in 16 bits it is at the level of the format's last
    /// bit, as it is for the EQ and the resampler there.
    pub fn volume(&self) -> Option<SoftVolume> {
        (self.shared.volume_step > 0.0).then(|| SoftVolume(self.shared.volume.clone()))
    }

    /// Start at `gain` rather than at full level (see [`Self::volume`]), with no glide: for
    /// before the device pulls its first buffer, so a playback never opens louder than the
    /// listener left the volume. False when this playback has no software volume.
    pub fn start_at_volume(&self, gain: f32) -> bool {
        let Some(v) = self.volume() else { return false };
        v.set(gain);
        self.shared.volume_now.store(v.gain().to_bits(), Ordering::Relaxed);
        true
    }

    /// How far the software volume turns the samples down, in dB (below 0), while it is under
    /// full level: the path isn't bit-perfect then, whatever [`SignalPath::bit_perfect`] says
    /// of the rest of it. None at full level, and where there is no software volume. Silence
    /// reads as −144 dB (a number, so it survives JSON).
    pub fn volume_db(&self) -> Option<f64> {
        let gain = f32::from_bits(self.shared.volume.load(Ordering::Relaxed));
        (gain < 1.0).then(|| (20.0 * f64::from(gain).log10()).max(-144.0))
    }

    /// Turn the fades on or off for what plays now (see [`PlayOptions::fades`]). A playback
    /// that never fades (DoP) stays that way. PCM encoded to DSD keeps what it was started
    /// with: its only fade, the fade-in after a seek, is made on the render thread ahead of the
    /// encoder, and is not followed by this.
    pub fn set_fades(&self, on: bool) {
        let st = &self.shared;
        st.fade_len.store(if on { st.fade_max } else { 0 }, Ordering::Relaxed);
    }

    /// Before this playback is dropped while it sounds (stop, another track picked): pause it
    /// and wait for the fade to reach the device, so the sound doesn't end in a click. Returns
    /// at once when there is nothing to fade, and within a tenth of a second in any case.
    pub fn fade_out(&self) {
        let st = &self.shared;
        if st.fade_len.load(Ordering::Relaxed) == 0 || self.is_paused() || self.is_finished() || !st.sounding.load(Ordering::Relaxed) {
            return;
        }
        st.paused.store(true, Ordering::Relaxed);
        let deadline = Instant::now() + Duration::from_millis(100);
        while st.sounding.load(Ordering::Relaxed) && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(1));
        }
        // The callback has written the fade; give the device a moment to play it.
        std::thread::sleep(Duration::from_millis(15));
    }

    /// Have the render thread look at once at what was asked of it, or at the room in the ring,
    /// rather than after its nap ([`FULL_NAP`]). Never from a device's callback: it may take a
    /// system call.
    pub(crate) fn wake(&self) {
        if let Some(render) = &self.render {
            render.thread().unpark();
        }
    }

    /// Jump within the track being heard. False when this playback can't — then open the
    /// track anew at that point and start it there:
    /// - the point is far from the part of a long file held in memory;
    /// - the processing has already moved on to the next track (the last ~half second of
    ///   this one is still in the buffer).
    pub fn seek(&self, secs: f64) -> bool {
        let (tracks, [heard, cur, _]) = self.tidy();
        if self.shared.ring.is_some() && cur != heard {
            return false;
        }
        // SAFETY: owned by `tracks`, held locked.
        let t = unsafe { &*heard };
        let frame = ((secs.max(0.0) * t.sample_rate as f64) as usize).min(t.frames());
        if !t.can_seek_to(frame) {
            return false;
        }
        let s = &self.shared.slots;
        s.seek_track.store(heard, Ordering::Release);
        s.seek_req.store(frame, Ordering::Release);
        self.shared.finished.store(t.is_complete() && frame >= t.frames(), Ordering::Relaxed);
        drop(tracks);
        self.wake();
        true
    }

    /// A seek asked for that the device's callback hasn't taken up yet: a few buffers at most
    /// while it runs and isn't muted.
    fn seek_pending(&self) -> bool {
        // (In this order: a request no longer there was taken by a render thread that said so.)
        self.shared.slots.seek_req.load(Ordering::Acquire) != NO_SEEK
            || self.shared.ring.as_ref().is_some_and(|rs| rs.seeking.load(Ordering::Acquire))
            || self.shared.jump_pending()
    }

    /// The output was given back and its callback runs no more: take up in its place a seek it
    /// hadn't yet, which would stay half done otherwise (the position wrong, the render thread
    /// looking for the answer every millisecond). Call only once the callback has stopped: the
    /// ring has one reader.
    pub(crate) fn settle_seek(&self) {
        // (Played straight from the track, a seek still asked for is where it stands.)
        let Some(rs) = &self.shared.ring else { return };
        let deadline = Instant::now() + Duration::from_millis(500);
        while self.seek_pending() && Instant::now() < deadline {
            let generation = rs.flush_gen.load(Ordering::Acquire);
            if generation != rs.flush_ack.load(Ordering::Acquire) {
                rs.ring.discard();
                rs.played.store(0, Ordering::Relaxed);
                rs.flush_ack.store(generation, Ordering::Release);
            }
            std::thread::sleep(Duration::from_millis(1));
        }
    }

    /// Playback is waiting for audio that hasn't been decoded/downloaded yet.
    pub fn is_buffering(&self) -> bool {
        let t = self.heard();
        if t.is_complete() || self.is_finished() {
            return false;
        }
        match &self.shared.ring {
            None => self.shared.pos.load(Ordering::Relaxed) >= t.ready_frames(),
            Some(rs) => rs.starved.load(Ordering::Relaxed) && rs.ring.available() == 0,
        }
    }

    /// How far decoding/downloading has got, in seconds (for a buffer bar on the scrubber).
    pub fn buffered_secs(&self) -> f64 {
        let t = self.heard();
        t.ready_frames() as f64 / t.sample_rate as f64
    }

    /// The decoder stopped on an error (a dropped connection, a corrupt file).
    pub fn source_error(&self) -> Option<String> {
        self.heard().error()
    }

    /// Apply new equaliser settings to what plays, without a restart: the callback crossfades
    /// to them within a buffer (minimum phase), the FIR stage after the render buffer. False
    /// when this playback can't take them live — it started without the EQ, or the change
    /// needs a different FIR layout (phase mode, a curve added or removed): start a new one.
    pub fn update_eq(&self, eq: &EqPreset, bypass: bool) -> bool {
        let Some(rs) = &self.shared.ring else { return false };
        let Some(stage) = &rs.eq else { return false };
        let fits = match &rs.fir {
            Some(c) => c.designer.fits(Some(eq)),
            None => !eq.needs_fir(),
        };
        if !fits {
            return false;
        }
        let fs = rs.device_rate.round();
        stage.mailbox.post(IirPlan::new(eq, fs, rs.channels, eq.phase == Phase::Minimum));
        stage.mailbox.set_bypass(bypass);
        if let Some(c) = rs.fir.as_ref().filter(|c| c.designer.has_eq()) {
            c.post(c.designer.design(Some(eq), bypass));
        }
        true
    }
}

impl Drop for Playback {
    fn drop(&mut self) {
        if let (Some(rs), Some(handle)) = (&self.shared.ring, self.render.take()) {
            rs.quit.store(true, Ordering::Release);
            handle.thread().unpark();
            let _ = handle.join();
        }
    }
}

/// Looks out for a device that was given back in a long pause (`Player::release_output` of the
/// Windows and Linux outputs): no stream runs on it that would break when it is unplugged. Asked
/// whenever the app reads the status, it looks only every [`ReleasedWatch::EVERY`]; and one look
/// is not enough: a computer waking up, a hub starting over take their devices away for a moment.
#[cfg(any(windows, target_os = "linux", test))]
pub(crate) struct ReleasedWatch {
    next: Instant,
    missed: bool,
}

#[cfg(any(windows, target_os = "linux", test))]
impl ReleasedWatch {
    const EVERY: Duration = Duration::from_secs(2);

    pub(crate) fn new(now: Instant) -> Self {
        Self { next: now + Self::EVERY, missed: false }
    }

    /// True when `there` says no for the second look in a row.
    pub(crate) fn gone(&mut self, now: Instant, there: impl FnOnce() -> bool) -> bool {
        if now < self.next {
            return false;
        }
        self.next = now + Self::EVERY;
        let missing = !there();
        std::mem::replace(&mut self.missed, missing) && missing
    }
}

/// What `track` (whole in memory) sounds like through `dsp` at its own rate, as interleaved
/// samples: the live path itself — the render thread, and the callback with its equaliser —
/// pulled as fast as it runs instead of by a device's clock. No fades, no device, nothing
/// heard. (For comparing the processing blind: see [`crate::abx`].)
pub(crate) fn render_offline(track: Arc<Track>, dsp: &DspSettings) -> Result<Vec<f32>> {
    let rate = track.sample_rate as f64;
    let ch = track.channels;
    let opts = PlayOptions { exclusive: true, dsp: dsp.clone(), start_at: 0.0, start_paused: false, fades: false, native_dsd: false, bit_perfect_mode: false, crossfade: None, no_output: false };
    let plan = Plan {
        target: rate,
        start_frame: 0,
        lossy: crate::dsp::lossy::plan(&track, &opts.dsp.lossy),
        resampled: false,
        processing: true,
        dop: false,
        // PCM out, whatever `dsp.dsd_out` says: the chain runs as if it were unset.
        encode: None,
        route: Route::new(&track.layout, &track.layout),
    };
    let p = Playback::new(track.clone(), &opts, &plan, rate)?;
    let rs = p.shared.ring.as_ref().expect("a processing playback has a ring");
    const FRAMES: usize = 4096;
    let mut data = vec![0u8; FRAMES * ch * 4];
    let mut out: Vec<f32> = Vec::with_capacity(track.frames() * ch);
    let deadline = Instant::now() + Duration::from_secs(600);
    loop {
        // A full buffer, or all there will be.
        while rs.ring.available() < FRAMES * ch && !rs.render_done.load(Ordering::Acquire) {
            if Instant::now() > deadline {
                bail!("processing stalled");
            }
            // (Pulled faster than any device would: the ring runs short while it still naps.)
            p.wake();
            std::thread::sleep(Duration::from_micros(200));
        }
        let done = rs.render_done.load(Ordering::Acquire) && rs.ring.available() < FRAMES * ch;
        let got = p.shared.render(&mut [OutBuf { data: &mut data, channels: ch, format: OutFormat::F32 }]);
        out.extend(data[..got * ch * 4].chunks_exact(4).map(|b| f32::from_le_bytes([b[0], b[1], b[2], b[3]])));
        if done && rs.ring.available() == 0 {
            break;
        }
    }
    Ok(out)
}

/// How long the render thread sleeps while the ring is full. The ring holds half a second or
/// more, so this much less of it is no risk, and each wake-up costs battery: looking every 2 ms,
/// as it once did, woke a phone's processor hundreds of times a second to find nothing to do,
/// in a pause too. Whoever asks it for something meanwhile wakes it ([`Playback::wake`]).
const FULL_NAP: Duration = Duration::from_millis(50);

/// The render thread: pulls source audio from RAM, runs the processing chain, keeps the ring
/// topped up. Not realtime — it may sleep, and only has to stay ahead of the DAC on average.
///
/// At the end of a track it carries straight on with the one lined up next, through the same
/// chain (no reset: filters ring on across the join as they would within a track), and tells
/// the callback at which output frame the new track begins to be heard.
///
/// `leveled`: each track goes in at its own gain (volume levelling, peak headroom).
///
/// `encode`: PCM out becomes DSD here (see [`Plan::encode`]). After the chain come the EQ (or
/// the clamp to full scale), a fade-in where one is due, and the encoder, and the ring gets
/// the words. The position, `played`, the boundary of a join and the ring all count wire
/// frames, one per device frame, just as they count PCM frames otherwise. The encoder's state
/// runs on across a join like the filters'; a seek starts it, the chain and the EQ over.
///
/// `helper`: when encoding, the thread that runs the second half of the channels through the
/// chain (when `chain` is split) and the encoder, while this one runs the first (see
/// render_helper.rs). Owned here: it stops when this thread does.
#[allow(clippy::too_many_arguments)]
fn render_loop(
    slots: Arc<Slots>,
    rs: Arc<RingState>,
    mut chain: Chains,
    mut encode: Option<Encode>,
    mut helper: Option<Helper>,
    start_frame: usize,
    route: Route,
    leveled: bool,
) {
    // Our own thread: flush-to-zero for its whole life (the FIR's tails, see fpu.rs).
    let _ftz = crate::fpu::FlushDenormals::on();
    const BLOCK: usize = 2048;
    // A gain falls within one block, from a gain worked out for every frame of that block
    // (see the glide below).
    const _: () = assert!(crate::decode::LEVEL_LOOKAHEAD >= BLOCK + crate::dsp::loudness::TP_TAPS);
    let mut cur = slots.cur.load(Ordering::Acquire);
    let mut src = start_frame;
    // Where this stretch of the current track started (a seek, or 0 for a following track).
    let mut stretch = start_frame;
    let mut flushed = false;
    let mut out: Vec<f32> = Vec::new();
    // The track folded down to the program, when the route folds it.
    let mut folded: Vec<f32> = Vec::new();
    // Two tracks mixed, under a crossfade.
    let mut mixed: Vec<f32> = Vec::new();
    // A block on its way from one gain to another.
    let mut ramped: Vec<f32> = Vec::new();
    // The gain the last block of this stretch ended at (None: a new stretch, which starts at
    // its track's gain).
    let mut applied: Option<f64> = None;
    // The limit the current track's live meter gave the last block (see `Track::level_limit`).
    let mut last_limit = usize::MAX;
    let mut sent = 0usize;
    let nap = || std::thread::sleep(Duration::from_millis(2));
    // On Android: ask the system for CPU speed when the work gets heavy (see perf_hint.rs),
    // for the helper too.
    let mut load = Load { hint: crate::perf_hint::RenderHint::for_this_thread(helper.as_ref().and_then(Helper::tid)), ..Load::default() };

    while !rs.quit.load(Ordering::Acquire) {
        #[cfg(test)]
        rs.turns.fetch_add(1, Ordering::Relaxed);
        // SAFETY: `cur` stays in a slot (and so owned by the Playback) until we move it on.
        let track = unsafe { &*cur };
        if let Some(eq) = &rs.eq {
            eq.mailbox.collect();
        }
        let seek = if slots.seek_req.load(Ordering::Acquire) == NO_SEEK {
            NO_SEEK
        } else {
            // (Said before the request goes: whoever finds it gone sees this.)
            rs.seeking.store(true, Ordering::Release);
            slots.seek_req.swap(NO_SEEK, Ordering::AcqRel)
        };
        if seek != NO_SEEK && slots.seek_track.load(Ordering::Acquire) == cur {
            src = seek.min(track.frames());
            stretch = src;
            applied = None;
            flushed = false;
            // A jump ends a crossfade: from there on only this track.
            slots.fading.store(std::ptr::null_mut(), Ordering::Release);
            rs.tail_out.store(false, Ordering::Release);
            chain.reset();
            if let Some(e) = &mut encode {
                e.reset(&rs, src == 0);
            }
            out.clear();
            sent = 0;
            rs.render_done.store(false, Ordering::Release);
            rs.base_frame.store(src, Ordering::Relaxed);
            let generation = rs.flush_gen.fetch_add(1, Ordering::AcqRel) + 1;
            // Wait for the callback to drop what's queued, so no pre-seek audio slips through.
            while rs.flush_ack.load(Ordering::Acquire) != generation {
                if rs.quit.load(Ordering::Acquire) {
                    return;
                }
                std::thread::sleep(Duration::from_millis(1));
            }
            rs.seeking.store(false, Ordering::Release);
            continue;
        }
        if seek != NO_SEEK {
            // For a track that no longer plays: nothing to do.
            rs.seeking.store(false, Ordering::Release);
        }
        let swap = slots.swap.load(Ordering::Acquire);
        if !swap.is_null() {
            // Carry on with another track from where this one is heard now: what the device
            // has played of the current stretch, in source frames.
            let at = rs.base_frame.load(Ordering::Relaxed) as f64 + rs.played.load(Ordering::Relaxed) as f64 * rs.source_rate / rs.device_rate;
            // Store the new slot before clearing the old one (see `Slots`).
            slots.cur.store(swap, Ordering::Release);
            let _ = slots.swap.compare_exchange(swap, std::ptr::null_mut(), Ordering::AcqRel, Ordering::Relaxed);
            cur = swap;
            // SAFETY: just stored in a slot, so the Playback owns it.
            src = (at.round() as usize).min(unsafe { &*cur }.frames());
            stretch = src;
            applied = None;
            flushed = false;
            slots.fading.store(std::ptr::null_mut(), Ordering::Release);
            rs.tail_out.store(false, Ordering::Release);
            chain.reset();
            // (`Playback::swap` refuses while encoding; should one get here, it starts over
            // like a seek.)
            if let Some(e) = &mut encode {
                e.reset(&rs, src == 0);
            }
            out.clear();
            sent = 0;
            rs.render_done.store(false, Ordering::Release);
            rs.base_frame.store(src, Ordering::Relaxed);
            let generation = rs.flush_gen.fetch_add(1, Ordering::AcqRel) + 1;
            // As for a seek: the callback fades out what it has, then drops the rest.
            while rs.flush_ack.load(Ordering::Acquire) != generation {
                if rs.quit.load(Ordering::Acquire) {
                    return;
                }
                std::thread::sleep(Duration::from_millis(1));
            }
            slots.heard.store(swap, Ordering::Release);
            continue;
        }

        if sent < out.len() {
            sent += rs.ring.push(&out[sent..]);
            if sent < out.len() {
                // (A token left from an earlier wake only makes this one short.)
                std::thread::park_timeout(FULL_NAP);
            }
            continue;
        }

        // Tell a windowed track where we read, before reading (see Track::claim).
        src = track.claim(src);
        // Read `complete` before the slice: if it was already complete, the slice is final.
        let complete = track.is_complete();
        // A crossfade into the next track (one join at a time): this one is read up to where
        // the overlap starts, and the next one takes over from there.
        let xf_next = slots.next.load(Ordering::Acquire);
        let overlap = if complete && !xf_next.is_null() && rs.boundary.load(Ordering::Acquire) == NO_BOUNDARY && slots.fading.load(Ordering::Acquire).is_null() {
            // SAFETY: in a slot, so owned by the Playback.
            let n = overlap_for(track, unsafe { &*xf_next }, slots.next_overlap.load(Ordering::Acquire));
            // (Lined up later than the overlap was due: what is left of this track.)
            n.min(track.frames().saturating_sub(src))
        } else {
            0
        };
        let end = track.frames() - overlap;
        // The start of this track, with the end of the one before under it: blocks that stop
        // where the overlap does.
        let under = Tail::load(&slots).filter(|t| src < t.len);
        let mut max = match &under {
            Some(t) => BLOCK.min(t.len - src),
            None => BLOCK.min(end.saturating_sub(src)),
        };
        if leveled {
            // Only what the track's live meter has measured, and a block more: the gain read
            // below (after this, so at least as new) already covers every frame up to here.
            // Nothing found here yet is "not there yet", never the end: a complete track is
            // never held back (its measurement ended before `complete` was stored, and
            // `complete` was read above).
            let limit = track.level_limit();
            if limit < last_limit {
                // A meter attached while the track plays: the gain so far was not worked out
                // by it, so nothing glides from that gain (see the glide below).
                applied = None;
            }
            last_limit = limit;
            max = max.min(limit.saturating_sub(src));
        }
        let input = if max == 0 { &[][..] } else { track.slice(src, max) };
        if input.is_empty() {
            if !complete {
                rs.starved.store(true, Ordering::Relaxed);
            } else if !flushed && chain.finishing() {
                // The tail is on its way out, a block at a time (a long upsampling filter's
                // can be many seconds): nothing joins on any more.
                flushed = tail(&mut chain, encode.as_mut(), helper.as_mut(), &rs, &mut load, &mut out);
                sent = 0;
                continue;
            } else if !flushed {
                let next = slots.next.load(Ordering::Acquire);
                if overlap > 0 && next != xf_next {
                    // Stopped short for a crossfade into a track no longer lined up: read on.
                    continue;
                }
                if next.is_null() {
                    // The end: let the chain's tail out (filter delay, resampler). From here
                    // a track lined up late can't join; queue_next says so.
                    rs.tail_out.store(true, Ordering::SeqCst);
                    if !slots.next.load(Ordering::SeqCst).is_null() {
                        // Lined up just now, before it could see `tail_out`: join after all.
                        rs.tail_out.store(false, Ordering::Release);
                        continue;
                    }
                    flushed = tail(&mut chain, encode.as_mut(), helper.as_mut(), &rs, &mut load, &mut out);
                    sent = 0;
                    continue;
                }
                if rs.boundary.load(Ordering::Acquire) == NO_BOUNDARY {
                    // The next track joins on. Its first frame is heard once the device has
                    // played this track's remaining frames (at the device rate) — up to where
                    // the overlap starts, when they cross.
                    let rest = (end.saturating_sub(stretch)) as f64 * rs.device_rate / rs.source_rate;
                    if overlap > 0 {
                        // This track's end goes on under the next one's start. Into `fading`
                        // before it leaves `cur` (see `Slots`).
                        slots.xf_from.store(end, Ordering::Relaxed);
                        slots.xf_len.store(overlap, Ordering::Relaxed);
                        slots.fading.store(cur, Ordering::Release);
                    }
                    slots.cur.store(next, Ordering::Release);
                    let _ = slots.next.compare_exchange(next, std::ptr::null_mut(), Ordering::AcqRel, Ordering::Relaxed);
                    rs.boundary.store(rest.round() as u64, Ordering::Release);
                    cur = next;
                    src = 0;
                    stretch = 0;
                    applied = None;
                    continue;
                }
                // A very short track is still waiting to be heard: one join at a time.
            } else {
                rs.render_done.store(true, Ordering::Release);
            }
            nap();
            continue;
        }
        rs.starved.store(false, Ordering::Relaxed);
        let mut gain = if leveled { track.gain() as f64 } else { 1.0 };
        // The gain never steps inside a stretch of a track: it glides, a block at a time. A
        // fall is done within this one block. Why that is safe: this block lies below the
        // limit read for the last one plus a block (LEVEL_LOOKAHEAD covers a block and the
        // meter's own delay), so every frame of it had been measured, with the peaks between
        // its samples, when the gain we leave was worked out; the gain we go to
        // covers them too; and every gain in between lies between the two. A fall spread over
        // more blocks would play later frames at a gain worked out without them. A rise is
        // slower (LEVEL_RISE_DB_PER_SEC): a level that settles after the start comes up
        // gently rather than jumping.
        let frames = input.len() / track.channels;
        let ramp = match applied {
            Some(from) if from != gain => {
                let to = if gain < from {
                    gain
                } else {
                    gain.min(from * 10f64.powf(LEVEL_RISE_DB_PER_SEC / 20.0 * frames as f64 / track.sample_rate as f64))
                };
                Some((from, to))
            }
            _ => None,
        };
        applied = Some(ramp.map_or(gain, |(_, to)| to));
        // The gain at frame `i` of the block: from where the last block ended, reaching the
        // block's end gain at its last frame.
        let ramp_at = |i: usize| match ramp {
            Some((from, to)) => {
                let t = (i + 1) as f64 / frames as f64;
                from * (1.0 - t) + to * t
            }
            None => gain,
        };
        let input = match &under {
            // Under a crossfade: the two mixed, each at its own gain, before the chain.
            Some(t) => {
                t.track.claim(t.from + src);
                let out_gain = if leveled { t.track.gain() } else { 1.0 };
                mixed.clear();
                for (i, frame) in input.chunks_exact(track.channels).enumerate() {
                    let (g_out, g_in) = crossfade_gains(src + i, t.len);
                    let in_gain = ramp_at(i) as f32;
                    for (c, &s) in frame.iter().enumerate() {
                        mixed.push(s * in_gain * g_in + t.track.sample(t.from + src + i, c) * out_gain * g_out);
                    }
                }
                gain = 1.0;
                &mixed[..]
            }
            None if ramp.is_some() => {
                ramped.clear();
                for (i, frame) in input.chunks_exact(track.channels).enumerate() {
                    let g = ramp_at(i);
                    ramped.extend(frame.iter().map(|&s| (s as f64 * g) as f32));
                }
                gain = 1.0;
                &ramped[..]
            }
            // A steady gain: applied by the chain, as it always was.
            None => input,
        };
        src += input.len() / track.channels;
        if under.as_ref().is_some_and(|t| src >= t.len) {
            // Through: the track before is no longer read.
            slots.fading.store(std::ptr::null_mut(), Ordering::Release);
        }
        let t = Instant::now();
        let processed = if route.folds() {
            route.fold_block(input, &mut folded);
            chain.process(&folded, gain, false, helper.as_mut())
        } else {
            chain.process(input, gain, false, helper.as_mut())
        };
        let (frames_in, frames_out) = (input.len() / track.channels, processed.len() / rs.channels);
        match &mut encode {
            Some(e) => {
                e.run(&rs, processed, &mut out, helper.as_mut());
                // (The EQ and the encoder are work of this thread too.)
                load.add(&rs, t.elapsed(), frames_in, frames_out);
            }
            None => {
                load.add(&rs, t.elapsed(), frames_in, frames_out);
                out.clear();
                // Not clamped yet: the callback's EQ may still lower the level (its preamp).
                out.extend(processed.iter().map(|&v| v as f32));
            }
        }
        sent = 0;
    }
}

/// One step of letting the chain's tail out at the end, into `out`. True once it is all out
/// (and, when encoding, the encoder's own after it).
fn tail(chain: &mut Chains, encode: Option<&mut Encode>, mut helper: Option<&mut Helper>, rs: &RingState, load: &mut Load, out: &mut Vec<f32>) -> bool {
    let t = Instant::now();
    let processed = chain.process(&[], 1.0, true, helper.as_deref_mut());
    match encode {
        Some(e) => {
            e.run(rs, processed, out, helper.as_deref_mut());
            if !chain.finishing() {
                e.finish(rs, out, helper);
            }
            load.add(rs, t.elapsed(), 0, out.len() / rs.channels);
        }
        None => {
            load.add(rs, t.elapsed(), 0, processed.len() / rs.channels);
            out.clear();
            out.extend(processed.iter().map(|&v| v as f32));
        }
    }
    !chain.finishing()
}

/// The render thread's end of PCM → DSD (see [`Plan::encode`]): what the callback does to PCM
/// on the processed path — the EQ, the clamp, a fade-in — done here instead, ahead of the
/// modulator, since no level can change after it. Pause, stop and the cut at a seek are
/// abrupt, as for a DSD track (the DAC mutes on idle DoP by itself).
///
/// The encoder is one for all channels, or one per half of them (`Encoder::for_channels`:
/// together they make exactly the words one would), the second half run on the render
/// thread's helper.
struct Encode {
    encoders: Vec<Encoder>,
    /// With two encoders: the first takes this many channels, the second the rest.
    half: usize,
    /// One block of PCM at the wire rate on its way to the encoder.
    pcm: Vec<f32>,
    words: Vec<u16>,
    /// With two encoders, each one's PCM and words.
    lane_pcm: [Vec<f32>; 2],
    lane_words: [Vec<u16>; 2],
    /// Length of the fade-in in wire frames; 0 = no fades (they were off when the playback
    /// was created: `Playback::set_fades` isn't followed here).
    fade_len: u32,
    /// Where the fade-in stands: 0 (silent) ..= `fade_len` (full level).
    fade: u32,
}

impl Encode {
    /// `channels` encoded as one, or (`split`, two channels or more) in two halves.
    fn new(out: DsdOut, channels: usize, split: bool, fade_len: u32, fade: u32) -> Self {
        let half = half(channels);
        let encoders = if split && half < channels {
            vec![Encoder::for_channels(out, 0..half), Encoder::for_channels(out, half..channels)]
        } else {
            vec![Encoder::new(out, channels)]
        };
        Self { encoders, half, pcm: Vec::new(), words: Vec::new(), lane_pcm: Default::default(), lane_words: Default::default(), fade_len, fade }
    }

    /// A seek (or a swap): start over, fading in unless the new place is the track's top.
    fn reset(&mut self, rs: &RingState, at_top: bool) {
        self.encoders.iter_mut().for_each(Encoder::reset);
        if let Some(eq) = &rs.eq {
            // SAFETY: while encoding, the render thread is the only one that runs the EQ: the
            // callback never touches it in this mode (see `Shared::render_words`).
            unsafe { eq.live() }.reset();
        }
        self.fade = if at_top { self.fade_len } else { 0 };
    }

    /// One block from the chain (program channels at the wire rate) into words, which go
    /// into `out` (replacing what it held) as their numeric values (see `RingState::ring`).
    fn run(&mut self, rs: &RingState, block: &[f64], out: &mut Vec<f32>, helper: Option<&mut Helper>) {
        let ch = rs.channels;
        self.pcm.clear();
        self.pcm.extend(block.iter().map(|&v| v as f32));
        // The EQ, or just the clamp to full scale, as the callback does them on PCM.
        let peak = match &rs.eq {
            // SAFETY: as in `reset`: this thread is the EQ's only one in this mode.
            Some(eq) => unsafe { eq.live() }.process(&eq.mailbox, &mut self.pcm),
            None => self.pcm.iter_mut().fold(0f32, |m, s| {
                let p = m.max(s.abs());
                *s = s.clamp(-1.0, 1.0);
                p
            }),
        };
        rs.peak.fetch_max(peak.to_bits(), Ordering::Relaxed);
        if self.fade < self.fade_len {
            for frame in self.pcm.chunks_exact_mut(ch) {
                if self.fade >= self.fade_len {
                    break;
                }
                let g = fade_gain(self.fade + 1, self.fade_len);
                frame.iter_mut().for_each(|s| *s *= g);
                self.fade += 1;
            }
        }
        self.encode(ch, helper);
        out.clear();
        out.extend(self.words.iter().map(|&w| w as f32));
    }

    /// The end of the stream: silence through the encoder for as long as its delay and 2 ms
    /// more, appended to `out`, so the last of the music is out and the stream ends in coded
    /// silence rather than in the middle of a waveform.
    fn finish(&mut self, rs: &RingState, out: &mut Vec<f32>, helper: Option<&mut Helper>) {
        let frames = self.encoders[0].latency_frames() + (rs.device_rate * 0.002).ceil() as usize;
        self.pcm.clear();
        self.pcm.resize(frames * rs.channels, 0.0);
        self.encode(rs.channels, helper);
        out.extend(self.words.iter().map(|&w| w as f32));
    }

    /// `pcm` (`ch` channels) into `words`: one encoder, or the two halves at once.
    fn encode(&mut self, ch: usize, helper: Option<&mut Helper>) {
        self.words.clear();
        let [first, second] = match &mut self.encoders[..] {
            [one] => return one.process(&self.pcm, &mut self.words),
            [a, b] => [a, b],
            _ => unreachable!("one encoder or two"),
        };
        let [pa, pb] = &mut self.lane_pcm;
        deinterleave(&self.pcm, ch, self.half, pa, pb);
        let [wa, wb] = &mut self.lane_words;
        wa.clear();
        wb.clear();
        let (pa, pb) = (&*pa, &*pb);
        crate::render_helper::join(helper, || first.process(pa, wa), || second.process(pb, wb));
        interleave(wa, wb, self.half, ch, &mut self.words);
    }
}

/// The render thread's chain: one for all the channels, or one per half of them, the second
/// half run on the render thread's helper (PCM to DSD: see render_helper.rs). Split only when
/// no stage mixes the channels (`Chain::separable`): then each half comes out exactly as it
/// would from one chain. (One value per playback, made before its render thread starts and
/// never moved after: the size of the unboxed variant costs nothing.)
#[allow(clippy::large_enum_variant)]
enum Chains {
    One(Chain),
    Two(Box<TwoChains>),
}

struct TwoChains {
    /// For the first `half` channels and for the rest.
    chains: [Chain; 2],
    half: usize,
    channels: usize,
    /// Each half's input, and the two outputs interleaved again.
    input: [Vec<f32>; 2],
    out: Vec<f64>,
}

/// The channels the render thread takes when the work is split: the first half (the left of a
/// pair), the helper the rest.
fn half(channels: usize) -> usize {
    channels.div_ceil(2)
}

impl Chains {
    /// [`Chain::new`]; with `split` (two channels or more), one chain per half of the
    /// channels, unless a stage mixes them.
    fn new(
        dsp: &DspSettings,
        lossy: Option<&LossyPlan>,
        fir: Option<(Arc<FirControl>, Arc<crate::dsp::fir::FirFilters>)>,
        in_rate: u32,
        out_rate: u32,
        channels: usize,
        split: bool,
    ) -> Self {
        let half = half(channels);
        if split && half < channels && Chain::separable(dsp, fir.is_some()) {
            let lane = |n| Chain::new(dsp, lossy, None, in_rate, out_rate, n);
            Chains::Two(Box::new(TwoChains { chains: [lane(half), lane(channels - half)], half, channels, input: Default::default(), out: Vec::new() }))
        } else {
            Chains::One(Chain::new(dsp, lossy, fir, in_rate, out_rate, channels))
        }
    }

    /// [`Chain::process`].
    fn process(&mut self, input: &[f32], gain: f64, last: bool, helper: Option<&mut Helper>) -> &[f64] {
        match self {
            Chains::One(c) => c.process(input, gain, last),
            Chains::Two(t) => {
                let TwoChains { chains: [a, b], half, channels, input: [ia, ib], out } = &mut **t;
                deinterleave(input, *channels, *half, ia, ib);
                let (ia, ib) = (&*ia, &*ib);
                crate::render_helper::join(
                    helper,
                    || {
                        a.process(ia, gain, last);
                    },
                    || {
                        b.process(ib, gain, last);
                    },
                );
                debug_assert_eq!(a.output().len() / *half, b.output().len() / (*channels - *half));
                debug_assert_eq!(a.finishing(), b.finishing());
                interleave(a.output(), b.output(), *half, *channels, out);
                out
            }
        }
    }

    fn reset(&mut self) {
        match self {
            Chains::One(c) => c.reset(),
            Chains::Two(t) => t.chains.iter_mut().for_each(Chain::reset),
        }
    }

    /// [`Chain::finishing`] (the halves always finish together).
    fn finishing(&self) -> bool {
        match self {
            Chains::One(c) => c.finishing(),
            Chains::Two(t) => t.chains[0].finishing(),
        }
    }
}

/// Interleaved frames of `ch` channels into the first `half` channels (`a`) and the rest (`b`).
fn deinterleave<T: Copy>(x: &[T], ch: usize, half: usize, a: &mut Vec<T>, b: &mut Vec<T>) {
    a.clear();
    b.clear();
    if (ch, half) == (2, 1) {
        a.extend(x.iter().step_by(2));
        b.extend(x.iter().skip(1).step_by(2));
        return;
    }
    for f in x.chunks_exact(ch) {
        a.extend_from_slice(&f[..half]);
        b.extend_from_slice(&f[half..]);
    }
}

/// The two halves from [`deinterleave`] (as many frames each) back into frames of `ch`, into
/// `out` (replacing what it held).
fn interleave<T: Copy>(a: &[T], b: &[T], half: usize, ch: usize, out: &mut Vec<T>) {
    out.clear();
    if (ch, half) == (2, 1) {
        out.extend(a.iter().zip(b).flat_map(|(&l, &r)| [l, r]));
        return;
    }
    for (fa, fb) in a.chunks_exact(half).zip(b.chunks_exact(ch - half)) {
        out.extend_from_slice(fa);
        out.extend_from_slice(fb);
    }
}

/// The render thread's tally for [`Playback::load`]: time in the chain (from the start of a
/// block to its end on the render thread, waits for the helper's half included), and the
/// audio that went in and came out, since it was last published. The same timings feed the thread's
/// performance hint session, where there is one.
#[derive(Default)]
struct Load {
    busy: Duration,
    frames_in: usize,
    frames_out: usize,
    hint: Option<crate::perf_hint::RenderHint>,
}

impl Load {
    /// Count one `chain.process` call (with the EQ and the encoder after it, when encoding):
    /// `took`, `frames_in` source frames, `frames_out` device frames. Published once a second
    /// of audio has come out. The work is set against the longer of what went in and what came
    /// out: a long filter takes seconds of input before its first output (and after each
    /// seek), and lets its tail out with no input at the end.
    fn add(&mut self, rs: &RingState, took: Duration, frames_in: usize, frames_out: usize) {
        if let Some(h) = &mut self.hint {
            // This call's audio, measured as below.
            let secs = (frames_out as f64 / rs.device_rate).max(frames_in as f64 / rs.source_rate);
            if !h.add(took, secs) {
                self.hint = None;
            }
        }
        self.busy += took;
        self.frames_in += frames_in;
        self.frames_out += frames_out;
        let out_secs = self.frames_out as f64 / rs.device_rate;
        if out_secs >= 1.0 {
            let secs = out_secs.max(self.frames_in as f64 / rs.source_rate);
            rs.load.store(((self.busy.as_secs_f64() / secs) as f32).to_bits(), Ordering::Relaxed);
            self.busy = Duration::ZERO;
            self.frames_in = 0;
            self.frames_out = 0;
        }
    }
}

/// What follows a stretch of frames in a direct-path callback.
#[derive(Clone, Copy, PartialEq, Eq)]
enum After {
    /// Silence for the rest of the callback: the end, a pause, a track still loading.
    Stop,
    /// More of the same track: a crossfade's overlap ends here, or the one it was to cross
    /// into is no longer lined up.
    Again,
    /// The next track, gapless or into a crossfade.
    Join,
}

impl Shared {
    /// Fill the device's buffers for one callback. Realtime-safe: no locks, no allocation.
    /// Returns how many frames came from the music; the rest of the buffers (paused, still
    /// decoding, the end) is silence. A DAC plays that silence; a network stream leaves it
    /// out and waits.
    #[inline]
    pub(crate) fn render(&self, buffers: &mut [OutBuf<'_>]) -> usize {
        // The software volume for this callback (see `Playback::volume`): from where the last
        // one left it towards the one asked for. Nearly always full level, which costs two
        // loads here and multiplies nothing.
        let gain = Gain {
            from: f32::from_bits(self.volume_now.load(Ordering::Relaxed)),
            to: f32::from_bits(self.volume.load(Ordering::Relaxed)),
            step: self.volume_step,
        };
        let done = self.render_at(buffers, None, gain);
        if !gain.is_unity() {
            // The gain moves with the device's clock, music or silence: a level changed during
            // a pause is there when the music is back.
            let frames = buffers.iter().find(|b| b.channels > 0).map_or(0, |b| b.data.len() / (b.channels * b.format.bytes()));
            if frames > 0 {
                self.volume_now.store(gain.at(frames - 1).to_bits(), Ordering::Relaxed);
            }
        }
        done
    }

    /// [`Shared::render`] for a native DSD stream of a playback planned as DoP: the same
    /// frames (one 16-bit payload per channel each) go into one USB transfer's bytes through
    /// the stream's `packer`, straight in its layout, with no DoP words in between; DSD
    /// silence where there is no music. `data` holds whole wire frames, every byte the
    /// layout's idle (as a USB stream hands its transfers over). Returns how many payload
    /// frames came from the music. Realtime-safe: no locks, no allocation.
    #[cfg_attr(
        not(any(test, target_os = "android")),
        expect(dead_code, reason = "only android_out drives USB DACs itself so far")
    )]
    pub(crate) fn render_native(&self, data: &mut [u8], packer: &mut crate::usb_audio::dsd::NativePacker) -> usize {
        // A byte the packer carries over belongs to what played before: not in front of a
        // jump elsewhere. (A seek that lands between this look and the render's own leaves at
        // most that one byte, eight DSD bits, at the cut.)
        if self.jump_pending() {
            packer.reset();
        }
        let payloads = packer.begin_prefilled(data);
        let mut out = NativeOut { data, packer, payloads };
        // (DSD has no software volume: a DoP plan keeps it at full level.)
        let played = self.render_at(&mut [], Some(&mut out), Gain { from: 1.0, to: 1.0, step: 0.0 });
        // The byte the packer carries is music only if the transfer's last payload was (past
        // the music it writes idle, and carries that the same way).
        let music_carried = packer.carrying() && payloads > 0 && played == payloads;
        let done = self.finished.load(Ordering::Relaxed) && !music_carried;
        self.native_state.store(if done { NATIVE_DONE } else { NATIVE_PLAYING }, Ordering::Release);
        played
    }

    /// This playback goes out natively ([`Shared::render_native`]): call before its first
    /// render, so [`Playback::is_finished`] waits for the packer's last byte of music.
    #[cfg(any(test, target_os = "android"))]
    pub(crate) fn mark_native(&self) {
        self.native_state.store(NATIVE_PLAYING, Ordering::Release);
    }

    /// Whether the next callback starts somewhere else than where this one ended: a seek in
    /// the track that plays, another track swapped in, or the ring flushed for a seek.
    fn jump_pending(&self) -> bool {
        let slots = &*self.slots;
        match &self.ring {
            None => {
                let seek = slots.seek_req.load(Ordering::Acquire);
                (seek != NO_SEEK && slots.seek_track.load(Ordering::Acquire) == slots.cur.load(Ordering::Acquire))
                    || !slots.swap.load(Ordering::Acquire).is_null()
            }
            Some(rs) => rs.flush_gen.load(Ordering::Acquire) != rs.flush_ack.load(Ordering::Relaxed),
        }
    }

    /// [`Shared::render`] with the software volume `gain`, which the samples written get
    /// (never DSD). Into `native` instead of `buffers` when given (a DoP playback only).
    #[inline]
    fn render_at(&self, buffers: &mut [OutBuf<'_>], mut native: Option<&mut NativeOut<'_>>, gain: Gain) -> usize {
        // The EQ's filters decay into denormals on quiet passages, which run many times
        // slower on the CPU and can make the callback miss its deadline.
        let _ftz = crate::fpu::FlushDenormals::on();
        let st = self;
        let slots = &*st.slots;
        let paused = st.paused.load(Ordering::Relaxed);
        let frames = match &native {
            Some(n) => n.payloads,
            None => buffers.iter().find(|b| b.channels > 0).map(|b| b.data.len() / (b.channels * b.format.bytes())).unwrap_or(0),
        };

        match &st.ring {
            // Bit-perfect path: straight from the decoded track, on into the next one.
            None => {
                let fade_len = st.fade_len.load(Ordering::Relaxed);
                let mut level = st.fade.load(Ordering::Relaxed);
                let was_sounding = st.sounding.load(Ordering::Relaxed);
                let mut sounding = was_sounding;
                let mut cur = slots.cur.load(Ordering::Acquire);
                let seek = slots.seek_req.load(Ordering::Acquire);
                let mut done = 0;
                let mut peaks = [0f32; 2];
                // What is about to be cut off (a pause, a jump elsewhere) fades out first.
                // (Not for a seek meant for a track that no longer plays: nothing is cut.)
                let jumping = seek != NO_SEEK && slots.seek_track.load(Ordering::Acquire) == cur;
                // Another track is to carry on from here (see `Playback::swap`): this one
                // fades out like before a jump.
                let swap = slots.swap.load(Ordering::Acquire);
                if fade_len > 0 && sounding && level > 0 && (paused || jumping || !swap.is_null()) {
                    // SAFETY: `cur` is in a slot, so the Playback owns it.
                    let track = unsafe { &*cur };
                    let pos = track.claim(st.pos.load(Ordering::Relaxed));
                    let tail = Tail::load(slots).filter(|t| pos < t.len);
                    if let Some(t) = &tail {
                        t.track.claim(t.from + pos);
                    }
                    let want = (level as usize).min(frames);
                    let n = track.ready_frames().saturating_sub(pos).min(want);
                    let (route, from) = (&st.route, level);
                    peaks = fill(buffers, 0..n, n, gain, |f, dc| heard_sample(track, tail.as_ref(), route, pos + f, dc) * fade_gain(from - 1 - f as u32, fade_len));
                    st.pos.store(pos + n, Ordering::Relaxed);
                    if tail.is_some_and(|t| pos + n >= t.len) {
                        slots.fading.store(std::ptr::null_mut(), Ordering::Release);
                    }
                    done = n;
                    // (Fewer than wanted: the track ended or is still decoding — silence anyway.)
                    level = if n < want { 0 } else { level - n as u32 };
                    if level > 0 {
                        // The buffer is shorter than the fade: the rest next time.
                        st.fade.store(level, Ordering::Relaxed);
                        st.meter(peaks);
                        return done;
                    }
                    sounding = false;
                }
                if seek != NO_SEEK
                    && slots.seek_req.compare_exchange(seek, NO_SEEK, Ordering::AcqRel, Ordering::Relaxed).is_ok()
                    && slots.seek_track.load(Ordering::Acquire) == cur
                {
                    st.pos.store(seek, Ordering::Relaxed);
                    // A jump ends a crossfade: from there on only this track.
                    slots.fading.store(std::ptr::null_mut(), Ordering::Release);
                    // Into the middle of the track: fade in. To its top: its first samples
                    // as they are.
                    if fade_len > 0 {
                        level = if seek == 0 { fade_len } else { 0 };
                    }
                    sounding = false;
                }
                if !swap.is_null() {
                    // Store the new slots before clearing the old one (see `Slots`). The
                    // position stays: the new track picks up where the old one stopped.
                    slots.cur.store(swap, Ordering::Release);
                    slots.heard.store(swap, Ordering::Release);
                    let _ = slots.swap.compare_exchange(swap, std::ptr::null_mut(), Ordering::AcqRel, Ordering::Relaxed);
                    slots.fading.store(std::ptr::null_mut(), Ordering::Release);
                    cur = swap;
                    st.finished.store(false, Ordering::Relaxed);
                    if fade_len > 0 && was_sounding {
                        level = 0;
                    }
                    sounding = false;
                }
                loop {
                    // SAFETY: `cur` is in a slot, so the Playback owns it.
                    let track = unsafe { &*cur };
                    // Tell a windowed track where we read, before reading (see Track::claim).
                    let pos = track.claim(st.pos.load(Ordering::Relaxed));
                    // `complete` first: if decoding had finished, `ready` read after it is final.
                    let complete = track.is_complete();
                    let ready = track.ready_frames();
                    // The start of this track, with the end of the one before under it.
                    let tail = Tail::load(slots).filter(|t| pos < t.len);
                    if let Some(t) = &tail {
                        t.track.claim(t.from + pos);
                    }
                    // A crossfade into the next track (not while one is under way): this one
                    // ends where the overlap starts, and the next takes over from there.
                    let up = if complete && tail.is_none() { slots.next.load(Ordering::Acquire) } else { std::ptr::null_mut() };
                    let overlap = if up.is_null() {
                        0
                    } else {
                        // SAFETY: in a slot, so owned by the Playback.
                        let n = overlap_for(track, unsafe { &*up }, slots.next_overlap.load(Ordering::Acquire));
                        // (Lined up later than the overlap was due: what is left of this track.)
                        n.min(ready.saturating_sub(pos))
                    };
                    let end = ready - overlap;
                    // Past `ready` on a track still decoding = buffering: play silence, keep position.
                    let avail = if paused { 0 } else { end.saturating_sub(pos).min(frames - done) };
                    // Under a crossfade, no further than its overlap: the rest plays as it is.
                    let avail = match &tail {
                        Some(t) => avail.min(t.len - pos),
                        None => avail,
                    };
                    let at_end = !paused && complete && pos + avail >= end;
                    let next = if at_end { slots.next.load(Ordering::Acquire) } else { std::ptr::null_mut() };
                    // What follows these frames in this callback.
                    let after = if !paused && tail.as_ref().is_some_and(|t| pos + avail >= t.len) {
                        // The crossfade is through: this track on its own.
                        After::Again
                    } else if at_end && overlap > 0 && next != up {
                        // Stopped short for a crossfade into a track no longer lined up: on
                        // with this one (to its end, or into whatever is lined up now).
                        After::Again
                    } else if !next.is_null() {
                        After::Join
                    } else {
                        After::Stop
                    };
                    // Only these frames now when more follow; else silence after them.
                    let to = if after == After::Stop { frames } else { done + avail };
                    let route = &st.route;
                    let p = if let Some(n) = native.as_deref_mut() {
                        fill_native(n, done..to, avail, |f, dc| dop_sample(track, route, pos + f, dc))
                    } else if st.dop {
                        fill_dop(buffers, done..to, avail, &st.dop_phase, |f, dc| dop_sample(track, route, pos + f, dc))
                    } else if level < fade_len && avail > 0 {
                        // Picking up after a pause or a jump: fade in.
                        let from = level;
                        level = level.saturating_add(avail as u32).min(fade_len);
                        fill(buffers, done..to, avail, gain, |f, dc| heard_sample(track, tail.as_ref(), route, pos + f, dc) * fade_gain(from + 1 + f as u32, fade_len))
                    } else if tail.is_some() {
                        fill(buffers, done..to, avail, gain, |f, dc| heard_sample(track, tail.as_ref(), route, pos + f, dc))
                    } else {
                        fill(buffers, done..to, avail, gain, |f, dc| track_sample(track, route, pos + f, dc))
                    };
                    peaks = [peaks[0].max(p[0]), peaks[1].max(p[1])];
                    if avail > 0 {
                        sounding = true;
                    }
                    // Ran out mid-track while playing (a stream still loading): the sound was
                    // cut off, so it fades in when it is back.
                    if after == After::Stop && !paused && !at_end && done + avail < frames {
                        if sounding {
                            level = 0;
                        }
                        sounding = false;
                    }
                    done += avail;
                    st.pos.store(pos + avail, Ordering::Relaxed);
                    match after {
                        After::Stop => {
                            if at_end {
                                st.finished.store(true, Ordering::Relaxed);
                            }
                            break;
                        }
                        After::Again => {
                            if tail.is_some() {
                                // The track before is no longer read.
                                slots.fading.store(std::ptr::null_mut(), Ordering::Release);
                            }
                        }
                        After::Join => {
                            if overlap > 0 {
                                // This track's end goes on under the next one's start. Into
                                // `fading` before it leaves `cur` (see `Slots`).
                                slots.xf_from.store(end, Ordering::Relaxed);
                                slots.xf_len.store(overlap, Ordering::Relaxed);
                                slots.fading.store(cur, Ordering::Release);
                            }
                            // Store the new slot before clearing the old one (see `Slots`).
                            slots.cur.store(next, Ordering::Release);
                            slots.heard.store(next, Ordering::Release);
                            let _ = slots.next.compare_exchange(next, std::ptr::null_mut(), Ordering::AcqRel, Ordering::Relaxed);
                            st.pos.store(0, Ordering::Relaxed);
                            st.finished.store(false, Ordering::Relaxed);
                            slots.switches.fetch_add(1, Ordering::AcqRel);
                            cur = next;
                        }
                    }
                    if done >= frames {
                        break;
                    }
                }
                if paused {
                    sounding = false;
                }
                st.fade.store(settled(level, fade_len, st.fade_max, was_sounding, sounding), Ordering::Relaxed);
                st.sounding.store(sounding, Ordering::Relaxed);
                st.meter(peaks);
                done
            }
            // PCM encoded to DSD: words from the ring, packed as DoP.
            Some(rs) if rs.dop_words => self.render_words(rs, buffers, native, frames, paused),
            // Processed path: pre-rendered samples from the ring.
            Some(rs) => {
                // SAFETY: only this (IO) thread ever touches `scratch`.
                let scratch = unsafe { &mut *rs.scratch.get() };
                let fade_len = st.fade_len.load(Ordering::Relaxed);
                let mut level = st.fade.load(Ordering::Relaxed);
                let was_sounding = st.sounding.load(Ordering::Relaxed);
                let mut sounding = was_sounding;
                let ch = rs.channels;
                let piece = scratch.len() / ch;
                let route = &st.route;
                let mut got = 0;
                // Frames written that don't count as played: the old sound fading out in
                // front of a seek.
                let mut before_seek = 0;
                let mut peaks = [0f32; 2];
                // The EQ, or just the clamp to full scale; returns the block's peak.
                let finish = |block: &mut [f32]| match &rs.eq {
                    // SAFETY: this is the callback thread.
                    Some(eq) => unsafe { eq.live() }.process(&eq.mailbox, block),
                    None => block.iter_mut().fold(0f32, |m, s| {
                        let p = m.max(s.abs());
                        *s = s.clamp(-1.0, 1.0);
                        p
                    }),
                };
                let generation = rs.flush_gen.load(Ordering::Acquire);
                let flush = generation != rs.flush_ack.load(Ordering::Relaxed);
                // What is about to be cut off (a pause, a seek throwing the queue away) fades
                // out first.
                if fade_len > 0 && sounding && level > 0 && (paused || flush) {
                    let want = (level as usize).min(frames).min(piece);
                    let n = rs.ring.pop(&mut scratch[..want * ch]) / ch;
                    let block = &mut scratch[..n * ch];
                    rs.peak.fetch_max(finish(block).to_bits(), Ordering::Relaxed);
                    for (f, frame) in block.chunks_exact_mut(ch).enumerate() {
                        let g = fade_gain(level - 1 - f as u32, fade_len);
                        frame.iter_mut().for_each(|s| *s *= g);
                    }
                    peaks = fill(buffers, 0..n, n, gain, |f, dc| source_sample(scratch, ch, route, f, dc));
                    got = n;
                    if flush {
                        before_seek = n;
                    }
                    // (Fewer than wanted: the ring ran dry — silence anyway.)
                    level = if n < want { 0 } else { level - n as u32 };
                    if level == 0 {
                        sounding = false;
                    }
                }
                // Still fading out (a buffer shorter than the fade): the rest next time, and a
                // seek waits for it.
                let fading_out = fade_len > 0 && sounding && level > 0 && (paused || flush);
                if flush && !fading_out {
                    if let Some(eq) = &rs.eq {
                        // SAFETY: this is the callback thread.
                        unsafe { eq.live() }.reset();
                    }
                    rs.ring.discard();
                    rs.played.store(0, Ordering::Relaxed);
                    rs.flush_ack.store(generation, Ordering::Release);
                    rs.refilling.store(true, Ordering::Relaxed);
                    // Into the middle of the track: fade in. To its top: its first samples
                    // as they are.
                    if fade_len > 0 {
                        level = if rs.base_frame.load(Ordering::Relaxed) == 0 { fade_len } else { 0 };
                    }
                    sounding = false;
                }
                let hold = paused || fading_out;
                // In pieces of the scratch size; once the ring runs short, the rest is silence.
                while got < frames {
                    let want = (frames - got).min(piece);
                    let n = if hold { 0 } else { rs.ring.pop(&mut scratch[..want * ch]) / ch };
                    let block = &mut scratch[..n * ch];
                    rs.peak.fetch_max(finish(block).to_bits(), Ordering::Relaxed);
                    if level < fade_len && n > 0 {
                        // Picking up after a pause or a seek: fade in.
                        for (f, frame) in block.chunks_exact_mut(ch).enumerate() {
                            let g = fade_gain(level + 1 + f as u32, fade_len);
                            frame.iter_mut().for_each(|s| *s *= g);
                        }
                        level = level.saturating_add(n as u32).min(fade_len);
                    }
                    if n > 0 {
                        sounding = true;
                    }
                    let to = if n < want { frames } else { got + want };
                    let p = fill(buffers, got..to, n, gain, |f, dc| source_sample(scratch, ch, route, f, dc));
                    peaks = [peaks[0].max(p[0]), peaks[1].max(p[1])];
                    got += n;
                    if n < want {
                        // Ran dry mid-stream (a dropout, a stream still loading): the sound was
                        // cut off, so it fades in when it is back. (Before any sound — the
                        // ring first filling — the level stays: a track from its top starts
                        // at full level.)
                        if !hold {
                            if sounding {
                                level = 0;
                            }
                            sounding = false;
                        }
                        break;
                    }
                }
                if paused && !fading_out {
                    sounding = false;
                }
                st.fade.store(settled(level, fade_len, st.fade_max, was_sounding, sounding), Ordering::Relaxed);
                st.sounding.store(sounding, Ordering::Relaxed);
                st.meter(peaks);
                self.ring_played(rs, got, (got - before_seek) as u64, frames, paused, flush);
                got
            }
        }
    }

    /// Fill the device's buffers with silence of this playback's format, taking nothing from
    /// the music: the position, the ring, the fades and the meters stay as they are, so the
    /// next [`Shared::render`] starts where it would have. For the lead-in of a DAC that has to
    /// lock first. PCM gets zeros (silence in every [`OutFormat`]); DoP gets the DSD idle
    /// pattern under the next markers, advancing the same marker state `render` uses, so the
    /// alternation runs on unbroken into the first frame of music. Realtime-safe: no locks,
    /// no allocation.
    #[cfg_attr(
        not(any(test, target_os = "android")),
        expect(dead_code, reason = "only android_out sends a lead-in (its own USB driver) so far")
    )]
    pub(crate) fn render_idle(&self, buffers: &mut [OutBuf<'_>]) {
        let dop = self.dop || self.ring.as_ref().is_some_and(|rs| rs.dop_words);
        if dop {
            let frames = buffers
                .iter()
                .find(|b| b.channels > 0)
                .map(|b| b.data.len() / (b.channels * b.format.bytes()))
                .unwrap_or(0);
            fill_dop(buffers, 0..frames, 0, &self.dop_phase, |_, _| DOP_IDLE);
        } else {
            for b in buffers.iter_mut() {
                b.data.fill(0);
            }
        }
    }

    /// The processed path's bookkeeping at the end of a callback that wrote `got` of `frames`
    /// frames from the ring, `counted` of them played music: the position, the switch to the
    /// next track once its first frame is out, dropouts, and the end.
    #[inline(always)]
    fn ring_played(&self, rs: &RingState, got: usize, counted: u64, frames: usize, paused: bool, flush: bool) {
        let slots = &*self.slots;
        let played = rs.played.fetch_add(counted, Ordering::Relaxed) + counted;
        // The next track's first frame has reached the device: it is what plays now.
        let boundary = rs.boundary.load(Ordering::Acquire);
        if boundary != NO_BOUNDARY && played >= boundary {
            slots.heard.store(slots.cur.load(Ordering::Acquire), Ordering::Release);
            rs.played.store(played - boundary, Ordering::Relaxed);
            rs.base_frame.store(0, Ordering::Relaxed);
            rs.boundary.store(NO_BOUNDARY, Ordering::Release);
            slots.switches.fetch_add(1, Ordering::AcqRel);
        }
        if got == frames {
            // (Not while the old sound still fades out in front of a seek.)
            if !flush {
                rs.refilling.store(false, Ordering::Relaxed);
            }
        } else if !paused
            && !rs.refilling.load(Ordering::Relaxed)
            && !rs.starved.load(Ordering::Relaxed)
            && !rs.render_done.load(Ordering::Acquire)
        {
            rs.underruns.fetch_add(1, Ordering::Relaxed);
        }
        if !paused && got < frames && rs.render_done.load(Ordering::Acquire) && rs.ring.available() == 0 {
            self.finished.store(true, Ordering::Relaxed);
        }
    }

    /// The callback when the ring carries DSD words (PCM the render thread encoded): every
    /// device frame goes out as DoP under the next marker, the words while there are any, the
    /// idle pattern otherwise (paused, the ring dry, after the end). Nothing here changes a
    /// level — no EQ (the render thread ran it, and the callback must never touch it in this
    /// mode), no clamp, no fades: the words are bits, not samples. A seek drops what is queued
    /// at once.
    fn render_words(&self, rs: &RingState, buffers: &mut [OutBuf<'_>], mut native: Option<&mut NativeOut<'_>>, frames: usize, paused: bool) -> usize {
        // SAFETY: only this (IO) thread ever touches `scratch`.
        let scratch = unsafe { &mut *rs.scratch.get() };
        let ch = rs.channels;
        let piece = scratch.len() / ch;
        let route = &self.route;
        let generation = rs.flush_gen.load(Ordering::Acquire);
        let flush = generation != rs.flush_ack.load(Ordering::Relaxed);
        if flush {
            rs.ring.discard();
            rs.played.store(0, Ordering::Relaxed);
            rs.flush_ack.store(generation, Ordering::Release);
            rs.refilling.store(true, Ordering::Relaxed);
        }
        let mut got = 0;
        let mut peaks = [0f32; 2];
        // In pieces of the scratch size; once the ring runs short, the rest is idle DoP. Each
        // piece follows on from the last, so the markers run on unbroken (see `fill_dop`).
        while got < frames {
            let want = (frames - got).min(piece);
            let n = if paused { 0 } else { rs.ring.pop(&mut scratch[..want * ch]) / ch };
            let block = &scratch[..n * ch];
            let to = if n < want { frames } else { got + want };
            // (A word is exact in f32; `as u16` takes it back.)
            let word = |f: usize, dc: usize| match route.program_channel(dc) {
                Some(pc) => block[f * ch + pc] as u16,
                None => DOP_IDLE,
            };
            let p = match native.as_deref_mut() {
                Some(out) => fill_native(out, got..to, n, word),
                None => fill_dop(buffers, got..to, n, &self.dop_phase, word),
            };
            peaks = [peaks[0].max(p[0]), peaks[1].max(p[1])];
            got += n;
            if n < want {
                break;
            }
        }
        // `fill_dop` reads the density as a DSD file's level (70 % modulation = PCM full scale);
        // here PCM full scale went into the encoder as `LEVEL` (50 %), so the meters show the
        // PCM level the music had before it was encoded.
        const TO_PCM: f32 = (1.0 / (crate::dsp::dsd_encode::LEVEL * PCM_GAIN)) as f32;
        self.meter(peaks.map(|p| p * TO_PCM));
        self.ring_played(rs, got, got as u64, frames, paused, flush);
        got
    }

    #[inline(always)]
    fn meter(&self, peaks: [f32; 2]) {
        for (m, p) in self.meter.iter().zip(peaks) {
            m.fetch_max(p.to_bits(), Ordering::Relaxed);
        }
    }
}

/// Write the device frames in `frames`: the first `avail` of them from `sample(i,
/// device_channel)` (i counted from the start of the range), silence after. `gain` is the
/// callback's software volume (`frames` counts from the callback's first frame, as it does):
/// at full level the samples are written as they are, otherwise each is scaled by its
/// frame's gain first. Returns the peak |sample| written to device channels 0 and 1.
#[inline(always)]
fn fill(
    buffers: &mut [OutBuf<'_>],
    frames: std::ops::Range<usize>,
    avail: usize,
    gain: Gain,
    sample: impl Fn(usize, usize) -> f32,
) -> [f32; 2] {
    let unity = gain.is_unity();
    let mut peaks = [0f32; 2];
    let mut first_channel = 0; // device channel index of this buffer's first channel
    for buf in buffers.iter_mut() {
        let (nch, fmt) = (buf.channels, buf.format);
        if nch == 0 {
            continue;
        }
        let all = buf.data.chunks_exact_mut(nch * fmt.bytes());
        for (f, frame) in all.skip(frames.start).take(frames.len()).enumerate() {
            // (One gain per frame: every channel moves together.)
            let g = if unity { 1.0 } else { gain.at(frames.start + f) };
            for (c, out) in frame.chunks_exact_mut(fmt.bytes()).enumerate() {
                let s = if f < avail { sample(f, first_channel + c) } else { 0.0 };
                let s = if unity { s } else { s * g };
                if let Some(p) = peaks.get_mut(first_channel + c) {
                    *p = p.max(s.abs());
                }
                fmt.write(out, s);
            }
        }
        first_channel += nch;
    }
    peaks
}

/// DoP counterpart of [`fill`]: in the device frames `frames`, `avail` frames of DSD from
/// `payload(i, device_channel)`, then the DSD idle pattern, every frame under the next marker
/// in the alternation. Returns a rough level per channel (DSD bit density over 256-bit
/// windows), for the meters.
#[inline(always)]
fn fill_dop(
    buffers: &mut [OutBuf<'_>],
    frames: std::ops::Range<usize>,
    avail: usize,
    phase: &AtomicBool,
    payload: impl Fn(usize, usize) -> u16,
) -> [f32; 2] {
    const WINDOW: usize = 16; // frames → 256 bits per channel
    let start = phase.load(Ordering::Relaxed);
    let mut written = 0;
    let mut peaks = [0f32; 2];
    let mut ones = [0u32; 2];
    let mut first_channel = 0;
    for buf in buffers.iter_mut() {
        let (nch, fmt) = (buf.channels, buf.format);
        if nch == 0 {
            continue;
        }
        let mut n = 0;
        let all = buf.data.chunks_exact_mut(nch * fmt.bytes());
        for (f, frame) in all.skip(frames.start).take(frames.len()).enumerate() {
            let marker: u32 = if start ^ (f & 1 == 1) { 0xFA } else { 0x05 };
            for (c, out) in frame.chunks_exact_mut(fmt.bytes()).enumerate() {
                let dc = first_channel + c;
                let p = if f < avail { payload(f, dc) } else { DOP_IDLE };
                if dc < 2 {
                    ones[dc] += p.count_ones();
                }
                fmt.write_dop(out, marker << 16 | p as u32);
            }
            if first_channel == 0 && (f + 1) % WINDOW == 0 {
                for c in 0..2 {
                    let level = (ones[c] as f32 / (8 * WINDOW) as f32 - 1.0).abs() * PCM_GAIN as f32;
                    peaks[c] = peaks[c].max(level);
                    ones[c] = 0;
                }
            }
            n = f + 1;
        }
        written = written.max(n);
        first_channel += nch;
    }
    phase.store(start ^ (written & 1 == 1), Ordering::Relaxed);
    peaks
}

/// Native counterpart of [`fill_dop`]: payload frames `frames` of the transfer, the first
/// `avail` from `payload(i, device_channel)`, then DSD silence, written by the packer straight
/// into the wire's layout. The same rough level per channel for the meters.
#[inline(always)]
fn fill_native(out: &mut NativeOut<'_>, frames: std::ops::Range<usize>, avail: usize, payload: impl Fn(usize, usize) -> u16) -> [f32; 2] {
    const WINDOW: usize = 16; // frames → 256 bits per channel
    let channels = out.packer.channels();
    let mut peaks = [0f32; 2];
    let mut ones = [0u32; 2];
    for (f, n) in frames.enumerate() {
        for dc in 0..channels {
            let p = if f < avail { payload(f, dc) } else { DOP_IDLE };
            if dc < 2 {
                ones[dc] += p.count_ones();
            }
            out.packer.put(out.data, n, dc, p);
        }
        if (f + 1) % WINDOW == 0 {
            for c in 0..2 {
                let level = (ones[c] as f32 / (8 * WINDOW) as f32 - 1.0).abs() * PCM_GAIN as f32;
                peaks[c] = peaks[c].max(level);
                ones[c] = 0;
            }
        }
    }
    peaks
}

#[inline(always)]
fn dop_sample(track: &Track, route: &Route, frame: usize, device_channel: usize) -> u16 {
    // DoP only ever goes channel for channel (see `plan`).
    match route.program_channel(device_channel) {
        Some(c) => track.dop_payload(frame, c),
        None => DOP_IDLE,
    }
}

#[inline(always)]
fn track_sample(track: &Track, route: &Route, frame: usize, device_channel: usize) -> f32 {
    match route.program_channel(device_channel) {
        Some(pc) => route.program_sample(pc, |c| track.sample(frame, c)),
        None => 0.0,
    }
}

/// From the ring, which holds program channels already folded down.
#[inline(always)]
fn source_sample(samples: &[f32], channels: usize, route: &Route, frame: usize, device_channel: usize) -> f32 {
    match route.program_channel(device_channel) {
        Some(pc) => samples[frame * channels + pc],
        None => 0.0,
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    /// The processed path end to end, as a device would pull it: the EQ runs in the callback,
    /// takes edits live, and the compare bypass and the linear-phase FIR work there too.
    mod eq_path {
        use super::*;
        use crate::decode::TrackMeta;
        use crate::dsp::eq::Band;
        use crate::dsp::eq::FilterKind;

        const FS: u32 = 48_000;

        fn sine_track(secs: f64) -> Arc<Track> {
            let samples: Vec<f32> = (0..(FS as f64 * secs) as usize)
                .flat_map(|i| {
                    let v = ((2.0 * std::f64::consts::PI * 1000.0 * i as f64 / FS as f64).sin() * 0.1) as f32;
                    [v, v]
                })
                .collect();
            Arc::new(Track::from_samples(FS, 2, Some(24), &samples, TrackMeta::default()))
        }

        fn peak_eq(gain: f64, phase: Phase) -> EqPreset {
            EqPreset { phase, bands: vec![Band { kind: FilterKind::Peak, freq: 1000.0, gain, q: 1.0, ..Default::default() }], ..Default::default() }
        }

        fn start(eq: EqPreset) -> Playback {
            let opts = PlayOptions { dsp: DspSettings { eq: Some(eq), ..Default::default() }, ..Default::default() };
            let plan = Plan { target: FS as f64, start_frame: 0, lossy: None, resampled: false, processing: true, dop: false, encode: None, route: stereo_route() };
            Playback::new(sine_track(8.0), &opts, &plan, FS as f64).unwrap()
        }

        /// Pull `frames` from the callback, 512 at a time, waiting for the render thread like
        /// a real device's clock would. Returns the left channel.
        fn pull(p: &Playback, frames: usize) -> Vec<f32> {
            let rs = p.shared().ring.as_ref().unwrap();
            let mut out = Vec::new();
            let mut data = vec![0u8; 512 * 2 * 4];
            while out.len() < frames {
                while rs.ring.available() < 512 * 2 && !rs.render_done.load(Ordering::Acquire) {
                    std::thread::sleep(Duration::from_millis(1));
                }
                p.shared().render(&mut [OutBuf { data: &mut data, channels: 2, format: OutFormat::F32 }]);
                out.extend(data.chunks_exact(8).map(|f| f32::from_le_bytes(f[..4].try_into().unwrap())));
            }
            out
        }

        fn level_db(x: &[f32]) -> f64 {
            20.0 * (x.iter().fold(0f32, |m, v| m.max(v.abs())) as f64 / 0.1).log10()
        }

        fn until(what: impl Fn() -> bool) {
            let deadline = Instant::now() + Duration::from_secs(10);
            while !what() {
                assert!(Instant::now() < deadline, "timed out");
                std::thread::sleep(Duration::from_millis(1));
            }
        }

        /// With the ring full (a pause, or simply keeping up) the render thread sleeps: every
        /// wake-up costs a phone's battery, and there is nothing to do.
        #[test]
        fn a_full_ring_lets_the_render_thread_sleep() {
            let p = start(peak_eq(6.0, Phase::Minimum));
            p.set_paused(true);
            until(|| p.buffer_fill() == Some(1.0));
            let turns = || p.shared().ring.as_ref().unwrap().turns.load(Ordering::Relaxed);
            let before = turns();
            std::thread::sleep(Duration::from_millis(500));
            // (One turn a nap: 10. Looking every 2 ms, as it used to, made some 200.)
            let made = turns() - before;
            assert!(made <= 20, "{made} turns in half a second");
        }

        /// A seek and the end of a playback wake it: neither waits for the nap to end.
        #[test]
        fn a_napping_render_thread_is_woken_for_a_seek_and_the_end() {
            let p = start(peak_eq(6.0, Phase::Minimum));
            let generation = || p.shared().ring.as_ref().unwrap().flush_gen.load(Ordering::Acquire);
            let mut waited = Duration::ZERO;
            for i in 1..=20 {
                until(|| p.buffer_fill() == Some(1.0));
                let before = generation();
                let asked = Instant::now();
                assert!(p.seek(i as f64 / 10.0));
                until(|| generation() != before);
                waited += asked.elapsed();
                pull(&p, 512);
            }
            until(|| p.buffer_fill() == Some(1.0));
            let asked = Instant::now();
            drop(p);
            waited += asked.elapsed();
            // (Waiting the naps out would take half of 21 on average.)
            assert!(waited < FULL_NAP * 5, "{waited:?}");
        }

        /// An output given back just after a seek, before the device took it up: the playback
        /// stands where it was to go, and the render thread sleeps again.
        #[test]
        fn a_seek_the_device_never_took_up_is_settled() {
            let p = start(peak_eq(6.0, Phase::Minimum));
            pull(&p, 4096);
            for i in 1..=20 {
                p.set_paused(true);
                until(|| p.buffer_fill() == Some(1.0));
                assert!(p.seek(i as f64 / 10.0));
                p.settle_seek();
                assert!(!p.seek_pending());
                assert!((p.position_secs() - i as f64 / 10.0).abs() < 1e-3, "seek {i}: at {}", p.position_secs());
            }
            until(|| p.buffer_fill() == Some(1.0));
            let turns = || p.shared().ring.as_ref().unwrap().turns.load(Ordering::Relaxed);
            let before = turns();
            std::thread::sleep(Duration::from_millis(500));
            assert!(turns() - before <= 20);
        }

        /// A device given back is looked for now and then, and gone only when it stays away.
        #[test]
        fn a_released_device_is_gone_at_the_second_look() {
            let t0 = Instant::now();
            let at = |secs: u64| t0 + Duration::from_secs(secs);
            let mut w = ReleasedWatch::new(t0);
            assert!(!w.gone(at(1), || unreachable!("too early to look")));
            assert!(!w.gone(at(2), || true));
            // Away for a moment, and back.
            assert!(!w.gone(at(4), || false));
            assert!(!w.gone(at(5), || unreachable!("looked a second ago")));
            assert!(!w.gone(at(6), || true));
            assert!(!w.gone(at(8), || false));
            assert!(w.gone(at(10), || false));
        }

        /// A seek is pending from the moment it is asked for until the device has taken it up,
        /// with no gap between.
        #[test]
        fn a_seek_is_pending_until_the_device_takes_it_up() {
            let p = start(peak_eq(6.0, Phase::Minimum));
            p.set_paused(true);
            until(|| p.buffer_fill() == Some(1.0));
            assert!(!p.seek_pending());
            for i in 1..=20 {
                assert!(p.seek(i as f64 / 10.0));
                let deadline = Instant::now() + Duration::from_millis(10);
                while Instant::now() < deadline {
                    assert!(p.seek_pending(), "seek {i}: nothing was pulled");
                }
                until(|| {
                    pull(&p, 512);
                    !p.seek_pending()
                });
                assert!((p.position_secs() - i as f64 / 10.0).abs() < 1e-3, "seek {i}: at {}", p.position_secs());
            }
        }

        #[test]
        fn minimum_phase_edits_are_heard_within_a_buffer() {
            let p = start(peak_eq(6.0, Phase::Minimum));
            let a = pull(&p, 24_000);
            assert!((level_db(&a[12_000..]) - 6.0).abs() < 0.1, "{}", level_db(&a[12_000..]));
            assert!(p.update_eq(&peak_eq(-6.0, Phase::Minimum), false));
            let b = pull(&p, 6_000);
            // A 20 ms crossfade, then the new setting — no waiting for the render buffer.
            assert!((level_db(&b[2_048..]) + 6.0).abs() < 0.1, "{}", level_db(&b[2_048..]));
            let step = a.iter().chain(&b).collect::<Vec<_>>().windows(2).map(|w| (w[1] - w[0]).abs()).fold(0f32, f32::max);
            assert!(step < 0.03, "click: {step}");
            // Compare: the level-matched bypass.
            let eq = peak_eq(-6.0, Phase::Minimum);
            assert!(p.update_eq(&eq, true));
            let c = pull(&p, 6_000);
            assert!((level_db(&c[2_048..]) - eq.loudness_db(FS as f64)).abs() < 0.1);
        }

        #[test]
        fn linear_phase_runs_on_the_fir_and_updates_after_the_buffer() {
            let p = start(peak_eq(6.0, Phase::Linear));
            let a = pull(&p, 48_000);
            assert!((level_db(&a[24_000..]) - 6.0).abs() < 0.1, "{}", level_db(&a[24_000..]));
            assert!(p.update_eq(&peak_eq(-6.0, Phase::Linear), false));
            let b = pull(&p, 96_000);
            assert!((level_db(&b[60_000..]) + 6.0).abs() < 0.1, "{}", level_db(&b[60_000..]));
            // A different layout can't go live: phase change → the caller restarts.
            assert!(!p.update_eq(&peak_eq(-6.0, Phase::Minimum), false));
        }

        /// Linear phase: the preamp travels with the bands through the FIR, so turning a boost
        /// and the preamp that made room for it off together never plays the boost without
        /// it (the preamp would otherwise jump ~0.7 s ahead of the bands).
        #[test]
        fn linear_phase_preamp_changes_with_the_bands() {
            let mut eq = peak_eq(6.0, Phase::Linear);
            eq.preamp = -6.0;
            let p = start(eq);
            let a = pull(&p, 48_000);
            assert!(level_db(&a[24_000..]).abs() < 0.1, "{}", level_db(&a[24_000..]));
            assert!(p.update_eq(&peak_eq(0.0, Phase::Linear), false));
            let b = pull(&p, 96_000);
            assert!(level_db(&b).abs() < 0.1, "{}", level_db(&b));
        }
    }

    /// Gapless playback: tracks joined end to end, as the device hears them.
    mod gapless {
        use super::*;
        use crate::decode::TrackMeta;

        /// Stereo, every sample distinct: (start + i) / 2^20 on the left, its negative on the right.
        fn ramp(rate: u32, start: usize, frames: usize) -> Arc<Track> {
            let samples: Vec<f32> = (start..start + frames).flat_map(|i| {
                let v = (i + 1) as f32 / 1_048_576.0;
                [v, -v]
            }).collect();
            Arc::new(Track::from_samples(rate, 2, Some(24), &samples, TrackMeta::default()))
        }

        fn playback(first: Arc<Track>, processing: bool) -> Playback {
            let plan = Plan { target: first.sample_rate as f64, start_frame: 0, lossy: None, resampled: false, processing, dop: first.is_dop(), encode: None, route: stereo_route() };
            Playback::new(first.clone(), &PlayOptions::default(), &plan, first.sample_rate as f64).unwrap()
        }

        /// One callback of `frames` stereo F32 frames; returns the left channel.
        fn callback(p: &Playback, frames: usize) -> Vec<f32> {
            let mut data = vec![0u8; frames * 8];
            p.shared().render(&mut [OutBuf { data: &mut data, channels: 2, format: OutFormat::F32 }]);
            data.chunks_exact(8).map(|f| f32::from_le_bytes(f[..4].try_into().unwrap())).collect()
        }

        fn expected(frames: usize) -> Vec<f32> {
            (0..frames).map(|i| (i + 1) as f32 / 1_048_576.0).collect()
        }

        #[test]
        fn direct_path_joins_tracks_sample_for_sample() {
            let (a, b) = (ramp(44_100, 0, 10_000), ramp(44_100, 10_000, 7_000));
            let p = playback(a.clone(), false);
            assert!(p.queue_next(b.clone()));
            assert!(Arc::ptr_eq(&p.upcoming().unwrap(), &b));
            let mut out = Vec::new();
            // 997 frames a callback: the join falls inside one.
            while out.len() < 20_000 {
                out.extend(callback(&p, 997));
                if out.len() < 10_000 {
                    assert!(Arc::ptr_eq(&p.heard(), &a));
                }
            }
            assert_eq!(&out[..17_000], &expected(17_000)[..]);
            assert!(out[17_000..].iter().all(|&v| v == 0.0));
            assert!(Arc::ptr_eq(&p.heard(), &b));
            assert_eq!(p.switches(), 1);
            assert!(p.is_finished());
            assert!((p.duration_secs() - 7_000.0 / 44_100.0).abs() < 1e-9);
            // A is no longer kept.
            assert_eq!(Arc::strong_count(&a), 1);
        }

        #[test]
        fn processed_path_joins_tracks_and_switches_when_heard() {
            // A is longer than the ring, so it is lined up before the render thread gets to its end.
            let (a, b) = (ramp(48_000, 0, 60_000), ramp(48_000, 60_000, 20_000));
            let p = playback(a.clone(), true);
            assert!(p.queue_next(b.clone()));
            let rs = p.shared().ring.as_ref().unwrap();
            let mut out = Vec::new();
            while out.len() < 90_000 {
                while rs.ring.available() < 512 * 2 && !rs.render_done.load(Ordering::Acquire) {
                    std::thread::sleep(Duration::from_millis(1));
                }
                out.extend(callback(&p, 512));
                let heard_b = Arc::ptr_eq(&p.heard(), &b);
                // The switch follows what is heard, not what the render thread has reached.
                assert_eq!(heard_b, out.len() > 60_000, "at {}", out.len());
                if heard_b {
                    let want = (out.len() - 60_000) as f64 / 48_000.0;
                    assert!((p.position_secs() - want.min(p.duration_secs())).abs() < 1e-6);
                }
            }
            assert_eq!(&out[..80_000], &expected(80_000)[..]);
            assert!(p.is_finished());
            assert_eq!(p.underruns(), 0);
        }

        #[test]
        fn a_join_through_the_eq_does_not_click() {
            // One sine cut in two tracks: through a linear-phase EQ the join must not be heard.
            let fs = 48_000u32;
            let sine: Vec<f32> = (0..fs as usize * 2).flat_map(|i| {
                let v = ((2.0 * std::f64::consts::PI * 440.0 * i as f64 / fs as f64).sin() * 0.25) as f32;
                [v, v]
            }).collect();
            // Longer than the ring, so B is lined up before the render thread reaches the cut.
            let cut = 70_000 * 2;
            let a = Arc::new(Track::from_samples(fs, 2, Some(24), &sine[..cut], TrackMeta::default()));
            let b = Arc::new(Track::from_samples(fs, 2, Some(24), &sine[cut..], TrackMeta::default()));
            let eq = crate::dsp::eq::EqPreset {
                phase: Phase::Linear,
                bands: vec![crate::dsp::eq::Band { kind: crate::dsp::eq::FilterKind::Peak, freq: 2000.0, gain: -3.0, q: 1.0, ..Default::default() }],
                ..Default::default()
            };
            let opts = PlayOptions { dsp: DspSettings { eq: Some(eq), ..Default::default() }, ..Default::default() };
            let plan = Plan { target: fs as f64, start_frame: 0, lossy: None, resampled: false, processing: true, dop: false, encode: None, route: stereo_route() };
            let p = Playback::new(a, &opts, &plan, fs as f64).unwrap();
            assert!(p.queue_next(b));
            let rs = p.shared().ring.as_ref().unwrap();
            let mut out = Vec::new();
            while out.len() < 90_000 {
                while rs.ring.available() < 512 * 2 && !rs.render_done.load(Ordering::Acquire) {
                    std::thread::sleep(Duration::from_millis(1));
                }
                out.extend(callback(&p, 512));
            }
            // 440 Hz at 0.25: neighbouring samples differ by at most ~0.0145.
            let step = out[1_000..90_000].windows(2).map(|w| (w[1] - w[0]).abs()).fold(0f32, f32::max);
            assert!(step < 0.016, "click at the join: {step}");
            let level = out[68_000..72_000].iter().fold(0f32, |m, v| m.max(v.abs()));
            assert!((level - 0.25).abs() < 0.01, "level at the join {level}");
        }

        #[test]
        fn dop_markers_alternate_across_the_join() {
            fn dop(frames: usize, fill: u8) -> Arc<Track> {
                let t = Track::new_dop(2_822_400, 2, TrackMeta::default(), frames);
                t.push_dop(&vec![fill; frames * 4]);
                t.finish(None);
                Arc::new(t)
            }
            let (a, b) = (dop(1_001, 0x69), dop(700, 0x96));
            let p = playback(a, false);
            assert!(p.queue_next(b));
            let mut markers = Vec::new();
            let mut payload = Vec::new();
            for _ in 0..4 {
                let mut data = vec![0u8; 512 * 2 * 3];
                p.shared().render(&mut [OutBuf { data: &mut data, channels: 2, format: OutFormat::I24Packed }]);
                for f in data.chunks(6) {
                    markers.push(f[2]);
                    payload.push(f[1]);
                }
            }
            assert!(markers.windows(2).all(|w| w[0] != w[1]), "markers break");
            assert!(payload[..1_001].iter().all(|&b| b == 0x69));
            assert!(payload[1_001..1_701].iter().all(|&b| b == 0x96));
        }

        /// A lead-in on a DoP playback: idle DSD under the markers, which run on unbroken into
        /// the music, and the music from its first frame (nothing taken by the lead-in).
        #[test]
        fn dop_lead_in_keeps_the_markers_and_the_music() {
            let t = Track::new_dop(2_822_400, 2, TrackMeta::default(), 1_000);
            t.push_dop(&[0x69; 4_000]);
            t.finish(None);
            let p = playback(Arc::new(t), false);
            let mut words: Vec<[u8; 3]> = Vec::new();
            // Two idle pieces of odd lengths (the marker state carries across), then music.
            for (frames, idle) in [(7, true), (300, true), (512, false), (512, false)] {
                let mut data = vec![0u8; frames * 2 * 3];
                let bufs = &mut [OutBuf { data: &mut data, channels: 2, format: OutFormat::I24Packed }];
                if idle {
                    p.shared().render_idle(bufs);
                } else {
                    p.shared().render(bufs);
                }
                for f in data.chunks(6) {
                    assert_eq!(f[..3], f[3..], "both channels alike");
                    words.push([f[0], f[1], f[2]]);
                }
            }
            assert_eq!(words[0][2], 0x05, "the first marker");
            assert!(words.windows(2).all(|w| w[0][2] != w[1][2]), "markers break");
            let idle = DOP_IDLE.to_le_bytes();
            assert!(words[..307].iter().all(|w| w[..2] == idle), "the lead-in is the idle pattern");
            assert!(words[307..1_307].iter().all(|w| w[..2] == [0x69, 0x69]), "the whole track after it");
            assert!(words[1_307..].iter().all(|w| w[..2] == idle), "then idle again");
            assert_eq!(p.position_secs(), p.duration_secs());
        }

        /// A lead-in on a PCM playback is zeros, and the music then starts at its first frame,
        /// on both the direct and the processed path.
        #[test]
        fn pcm_lead_in_is_zeros_and_takes_nothing() {
            for processing in [false, true] {
                let p = playback(ramp(44_100, 0, 10_000), processing);
                for format in [OutFormat::I16, OutFormat::I24Packed, OutFormat::I32 { bits: 32 }, OutFormat::F32] {
                    let mut data = vec![0xAAu8; 300 * 2 * format.bytes()];
                    p.shared().render_idle(&mut [OutBuf { data: &mut data, channels: 2, format }]);
                    assert!(data.iter().all(|&b| b == 0), "{format:?}");
                }
                assert_eq!(p.position_secs(), 0.0);
                if processing {
                    let rs = p.shared().ring.as_ref().unwrap();
                    while rs.ring.available() < 512 * 2 {
                        std::thread::sleep(Duration::from_millis(1));
                    }
                }
                assert_eq!(callback(&p, 512), expected(512), "processing {processing}");
            }
        }

        #[test]
        fn a_different_rate_or_kind_does_not_join() {
            let p = playback(ramp(44_100, 0, 1_000), false);
            assert!(!p.queue_next(ramp(96_000, 0, 1_000)));
            let mono = Arc::new(Track::from_samples(44_100, 1, Some(16), &[0.0; 100], TrackMeta::default()));
            assert!(!p.queue_next(mono));
            assert!(p.upcoming().is_none());
            // Lined up, then the queue changed.
            assert!(p.queue_next(ramp(44_100, 0, 1_000)));
            p.clear_next();
            assert!(p.upcoming().is_none());
        }

        #[test]
        fn seeking_into_a_track_whose_end_is_already_rendered_asks_for_a_restart() {
            let (a, b) = (ramp(48_000, 0, 60_000), ramp(48_000, 60_000, 48_000));
            let p = playback(a, true);
            assert!(p.queue_next(b));
            assert!(p.seek(0.1), "A still being rendered: an ordinary seek");
            // Play until the render thread is on B while A's end is still in the ring.
            let slots = &p.shared().slots;
            let deadline = Instant::now() + Duration::from_secs(5);
            while slots.cur.load(Ordering::Acquire) == slots.heard.load(Ordering::Acquire) {
                assert!(Instant::now() < deadline);
                callback(&p, 512);
                std::thread::sleep(Duration::from_micros(200));
            }
            assert!(!p.seek(0.1));
        }

        /// Far from what a long file holds in memory, seek says no (the app then opens the file
        /// anew there); close by, it jumps as usual.
        #[test]
        fn a_seek_far_from_the_window_asks_for_a_restart() {
            let path = std::env::temp_dir().join(format!("hifi-seekwin-{}.wav", std::process::id()));
            crate::decode::tests::ramp_wav(&path, 48_000, 48_000 * 60);
            let t = crate::decode::open_windowed(&path, 4 << 20); // ≈ 11 s of the minute
            let p = playback(t.clone(), false);
            // Play 40 s, as fast as the decoder keeps up.
            let mut played = 0;
            while played < 48_000 * 40 {
                if t.ready_frames() > played + 4_096 || t.is_complete() {
                    callback(&p, 4_096);
                    played += 4_096;
                } else {
                    std::thread::sleep(Duration::from_millis(1));
                }
            }
            assert!(t.held_from() > 0);
            assert!(!p.seek(1.0), "the start is long gone");
            assert!(!p.seek(59.0), "the end isn't decoded yet");
            assert!(p.seek(39.0), "just behind: still held");
            // 10 ms of the old place fading out, 10 ms of the new one fading in, then every
            // sample as it is in the file.
            let out = callback(&p, 2_000);
            let want = |i: usize| ((39 * 48_000 + i - 480) % 30_000) as f32 / 32_768.0;
            assert_eq!(out[960], want(960));
            assert_eq!(out[1_999], want(1_999));
            drop(p);
            let _ = std::fs::remove_file(&path);
        }

        /// The render thread reads a windowed track right through, every sample as decoded.
        #[test]
        fn processing_plays_a_windowed_track_whole() {
            let path = std::env::temp_dir().join(format!("hifi-procwin-{}.wav", std::process::id()));
            crate::decode::tests::ramp_wav(&path, 48_000, 48_000 * 30);
            let t = crate::decode::open_windowed(&path, 2 << 20); // ≈ 5 s of the 30
            let p = playback(t.clone(), true);
            let rs = p.shared().ring.as_ref().unwrap();
            let mut out = Vec::new();
            while !p.is_finished() {
                if rs.ring.available() >= 1_024 * 2 || rs.render_done.load(Ordering::Acquire) {
                    out.extend(callback(&p, 1_024));
                } else {
                    std::thread::sleep(Duration::from_micros(200));
                }
            }
            assert!(out.len() >= 48_000 * 30);
            for (f, &v) in out[..48_000 * 30].iter().enumerate() {
                assert_eq!(v, ((f % 30_000) as f32) / 32_768.0, "frame {f}");
            }
            assert!(t.held_bytes() <= (2 << 20) + 3 * (1 << 16) * 8);
            drop(p);
            let _ = std::fs::remove_file(&path);
        }

        #[test]
        fn a_track_lined_up_after_the_tail_is_out_is_refused() {
            let p = playback(ramp(48_000, 0, 2_000), true);
            let rs = p.shared().ring.as_ref().unwrap();
            let deadline = Instant::now() + Duration::from_secs(5);
            while !rs.tail_out.load(Ordering::Acquire) {
                assert!(Instant::now() < deadline);
                std::thread::sleep(Duration::from_millis(1));
            }
            assert!(!p.queue_next(ramp(48_000, 0, 1_000)));
        }

        /// The left channel of a crossfade from `a` into `b` over `n` frames: `a` up to the
        /// overlap, the two mixed through it, then the rest of `b`.
        fn crossed(a: &Track, b: &Track, n: usize) -> Vec<f32> {
            let (af, bf) = (a.frames(), b.frames());
            let mut v: Vec<f32> = (0..af - n).map(|i| a.sample(i, 0)).collect();
            for i in 0..n {
                let (out, inn) = crossfade_gains(i, n);
                v.push(b.sample(i, 0) * inn + a.sample(af - n + i, 0) * out);
            }
            v.extend((n..bf).map(|i| b.sample(i, 0)));
            v
        }

        /// `out` against [`crossed`]'s `want`: sample for sample outside `mixed` (those parts
        /// are bit-perfect), within a millionth of the value inside it. The crossfade gains are a
        /// sine and a cosine, and on Apple platforms the optimiser may turn the pair into one
        /// `__sincosf_stret` call in one place and leave two `sinf`/`cosf` calls in another;
        /// the two disagree by an ulp on about one input in a hundred, so the mix here and in
        /// the playback code can differ in the last bit. A gain one frame off is still caught:
        /// that moves the mix by at least 3e-4 of the value.
        fn assert_crossed(out: &[f32], want: &[f32], mixed: std::ops::Range<usize>) {
            assert_eq!(out.len(), want.len());
            assert_eq!(&out[..mixed.start], &want[..mixed.start]);
            for i in mixed.clone() {
                assert!((out[i] - want[i]).abs() <= 1e-6 * want[i].abs(), "frame {i}: {} vs {}", out[i], want[i]);
            }
            assert_eq!(&out[mixed.end..], &want[mixed.end..]);
        }

        #[test]
        fn crossfade_gains_keep_the_power_and_end_where_they_should() {
            for n in [1usize, 2, 441, 44_100] {
                for i in 0..n {
                    let (out, inn) = crossfade_gains(i, n);
                    assert!((out * out + inn * inn - 1.0).abs() < 1e-5);
                }
                let (first_out, first_in) = crossfade_gains(0, n);
                assert!(first_out >= first_in);
                let (last_out, last_in) = crossfade_gains(n - 1, n);
                assert!(last_in >= last_out);
            }
        }

        #[test]
        fn direct_path_crossfades_and_leaves_the_rest_bit_perfect() {
            let (a, b) = (ramp(44_100, 0, 10_000), ramp(44_100, 50_000, 8_000));
            let p = playback(a.clone(), false);
            assert!(p.queue_next_crossfading(b.clone(), 2_000.0 / 44_100.0));
            let mut out = Vec::new();
            while out.len() < 20_000 {
                out.extend(callback(&p, 997));
                // B is what plays from the start of the overlap on, A only sounds under it.
                assert_eq!(Arc::ptr_eq(&p.heard(), &b), out.len() > 8_000, "at {}", out.len());
                assert_eq!(p.crossfading(), out.len() > 8_000 && out.len() < 10_000, "at {}", out.len());
                if out.len() > 8_000 && out.len() < 16_000 {
                    assert!((p.position_secs() - (out.len() - 8_000) as f64 / 44_100.0).abs() < 1e-9);
                }
            }
            let want = crossed(&a, &b, 2_000);
            assert_crossed(&out[..16_000], &want, 8_000..10_000);
            assert_ne!(out[9_000], b.sample(1_000, 0), "the two are mixed");
            assert!(out[16_000..].iter().all(|&v| v == 0.0));
            assert!(p.is_finished());
            assert_eq!(p.switches(), 1);
            p.heard();
            assert_eq!(Arc::strong_count(&a), 1, "A is no longer kept");
        }

        #[test]
        fn processed_path_crossfades_and_switches_when_the_overlap_is_heard() {
            // A is longer than the ring, so B is lined up before the render thread gets near
            // the overlap.
            let (a, b) = (ramp(48_000, 0, 60_000), ramp(48_000, 100_000, 30_000));
            let p = playback(a.clone(), true);
            assert!(p.queue_next_crossfading(b.clone(), 0.1));
            let rs = p.shared().ring.as_ref().unwrap();
            let mut out = Vec::new();
            while out.len() < 100_000 {
                while rs.ring.available() < 512 * 2 && !rs.render_done.load(Ordering::Acquire) {
                    std::thread::sleep(Duration::from_millis(1));
                }
                out.extend(callback(&p, 512));
                let heard_b = Arc::ptr_eq(&p.heard(), &b);
                assert_eq!(heard_b, out.len() > 55_200, "at {}", out.len());
                if heard_b && out.len() < 85_000 {
                    assert!((p.position_secs() - (out.len() - 55_200) as f64 / 48_000.0).abs() < 1e-6);
                }
            }
            let want = crossed(&a, &b, 4_800);
            assert_crossed(&out[..85_200], &want, 55_200..60_000);
            assert!(out[85_200..].iter().all(|&v| v == 0.0));
            assert!(p.is_finished());
            assert!(!p.crossfading());
            assert_eq!(p.underruns(), 0);
        }

        #[test]
        fn an_overlap_is_never_longer_than_half_of_either_track() {
            let (a, b) = (ramp(44_100, 0, 3_000), ramp(44_100, 50_000, 1_000));
            let p = playback(a.clone(), false);
            assert!(p.queue_next_crossfading(b.clone(), 10.0));
            let mut out = Vec::new();
            while out.len() < 4_000 {
                out.extend(callback(&p, 512));
            }
            let want = crossed(&a, &b, 500);
            assert_crossed(&out[..want.len()], &want, 2_500..3_000);
        }

        #[test]
        fn a_track_lined_up_late_crosses_over_what_is_left() {
            let (a, b) = (ramp(44_100, 0, 10_000), ramp(44_100, 50_000, 8_000));
            let p = playback(a.clone(), false);
            let mut out = Vec::new();
            while out.len() < 9_000 {
                out.extend(callback(&p, 500));
            }
            assert!(p.queue_next_crossfading(b.clone(), 4_000.0 / 44_100.0));
            while out.len() < 20_000 {
                out.extend(callback(&p, 500));
            }
            let want = crossed(&a, &b, 1_000);
            assert_crossed(&out[..want.len()], &want, 9_000..10_000);
        }

        #[test]
        fn a_seek_during_the_overlap_leaves_only_the_new_track() {
            let (a, b) = (ramp(44_100, 0, 10_000), ramp(44_100, 50_000, 8_000));
            let p = playback(a, false);
            p.set_fades(false);
            assert!(p.queue_next_crossfading(b.clone(), 4_000.0 / 44_100.0));
            let mut out = Vec::new();
            while out.len() < 7_000 {
                out.extend(callback(&p, 500));
            }
            assert!(p.crossfading());
            assert!(p.seek(0.0));
            let after = callback(&p, 500);
            assert!(!p.crossfading());
            let want: Vec<f32> = (0..500).map(|i| b.sample(i, 0)).collect();
            assert_eq!(after, want);
        }

        #[test]
        fn a_pause_in_the_overlap_fades_both_and_picks_the_mix_up_again() {
            let (a, b) = (ramp(44_100, 0, 10_000), ramp(44_100, 50_000, 8_000));
            let p = playback(a.clone(), false);
            assert!(p.queue_next_crossfading(b.clone(), 4_000.0 / 44_100.0));
            let mut out = Vec::new();
            while out.len() < 7_000 {
                out.extend(callback(&p, 500));
            }
            let want = crossed(&a, &b, 4_000);
            let fade = (44_100.0 * FADE_SECS) as usize;
            p.set_paused(true);
            let down = callback(&p, 500);
            // The mix goes on where it was, fading out (no jump to B alone).
            assert!((down[0] - want[7_000]).abs() < 0.01 * want[7_000].abs(), "{} vs {}", down[0], want[7_000]);
            assert!(down[fade..].iter().all(|&v| v == 0.0));
            assert!(p.crossfading());
            p.set_paused(false);
            let up = callback(&p, 2_000);
            let at = 7_000 + fade;
            for (i, &v) in up.iter().enumerate().skip(fade) {
                assert!((v - want[at + i]).abs() < 1e-6, "frame {}: {v} vs {}", at + i, want[at + i]);
            }
        }

        /// The output given back in a pause in the middle of an overlap, and Play: a new playback
        /// from there on goes on with the mix.
        #[test]
        fn a_playback_started_anew_in_the_overlap_goes_on_with_the_mix() {
            for processing in [false, true] {
                // (Longer than the ring: the render thread is not through with the overlap yet.)
                let (a, b) = (ramp(44_100, 0, 100_000), ramp(44_100, 200_000, 90_000));
                let anew = |start_frame, crossfade| {
                    let plan = Plan { target: 44_100.0, start_frame, lossy: None, resampled: false, processing, dop: false, encode: None, route: stereo_route() };
                    Playback::new(b.clone(), &PlayOptions { crossfade, ..PlayOptions::default() }, &plan, 44_100.0).unwrap()
                };
                let full = |p: &Playback, frames: usize| {
                    if let Some(rs) = &p.shared().ring {
                        while rs.ring.available() < frames * 2 && !rs.render_done.load(Ordering::Acquire) {
                            std::thread::sleep(Duration::from_millis(1));
                        }
                    }
                };
                let p = playback(a.clone(), processing);
                assert!(p.queue_next_crossfading(b.clone(), 1.0));
                assert!(p.crossfade_rest().is_none());
                let mut out = Vec::new();
                while out.len() < 60_000 {
                    full(&p, 500);
                    out.extend(callback(&p, 500));
                }
                assert!(p.crossfading() && Arc::ptr_eq(&p.heard(), &b));
                p.set_paused(true);
                callback(&p, 500);
                let at = (p.position_secs() * 44_100.0).round() as usize;
                let rest = p.crossfade_rest();
                assert!(rest.is_some());
                drop(p);

                let want = crossed(&a, &b, 44_100);
                let q = anew(at, rest.clone());
                assert!(q.crossfading() && Arc::ptr_eq(&q.heard(), &b));
                let mut out = Vec::new();
                while out.len() < 90_000 {
                    full(&q, 500);
                    out.extend(callback(&q, 500));
                }
                let fade = (44_100.0 * FADE_SECS) as usize;
                let from = 100_000 - 44_100 + at;
                for i in fade..want.len() - from {
                    assert!((out[i] - want[from + i]).abs() < 1e-6, "processing {processing}, frame {i}: {} vs {}", out[i], want[from + i]);
                }
                assert!(!q.crossfading());
                q.heard();
                drop((q, rest));
                assert_eq!(Arc::strong_count(&a), 1, "A is no longer kept");
            }
        }

        /// Only where the new playback starts inside the overlap, and can mix the two.
        #[test]
        fn a_crossfade_is_taken_up_only_inside_its_overlap() {
            let (a, b) = (ramp(44_100, 0, 10_000), ramp(44_100, 50_000, 8_000));
            let start = |track: &Arc<Track>, start_frame| {
                let rest = CrossfadeRest { before: a.clone(), from: 6_000, len: 4_000 };
                let plan = Plan { target: 44_100.0, start_frame, lossy: None, resampled: false, processing: false, dop: false, encode: None, route: stereo_route() };
                Playback::new(track.clone(), &PlayOptions { crossfade: Some(rest), ..PlayOptions::default() }, &plan, 44_100.0).unwrap()
            };
            assert!(start(&b, 3_999).crossfading());
            assert!(!start(&b, 4_000).crossfading());
            assert!(!start(&ramp(48_000, 0, 8_000), 0).crossfading());
        }

        #[test]
        fn the_crossfade_follows_a_track_replaced_in_the_queue() {
            let (a, b, c) = (ramp(44_100, 0, 10_000), ramp(44_100, 50_000, 8_000), ramp(44_100, 90_000, 8_000));
            let p = playback(a.clone(), false);
            assert!(p.queue_next_crossfading(b, 2_000.0 / 44_100.0));
            let mut out = Vec::new();
            while out.len() < 6_000 {
                out.extend(callback(&p, 500));
            }
            // The queue changed: C now, gapless.
            assert!(p.queue_next(c.clone()));
            while out.len() < 20_000 {
                out.extend(callback(&p, 500));
            }
            let mut want: Vec<f32> = (0..10_000).map(|i| a.sample(i, 0)).collect();
            want.extend((0..8_000).map(|i| c.sample(i, 0)));
            assert_eq!(&out[..18_000], &want[..]);
        }

        #[test]
        fn dop_never_crossfades() {
            fn dop(frames: usize, fill: u8) -> Arc<Track> {
                let t = Track::new_dop(2_822_400, 2, TrackMeta::default(), frames);
                t.push_dop(&vec![fill; frames * 4]);
                t.finish(None);
                Arc::new(t)
            }
            let p = playback(dop(1_001, 0x69), false);
            assert!(p.queue_next_crossfading(dop(700, 0x96), 1.0));
            let mut payload = Vec::new();
            for _ in 0..4 {
                let mut data = vec![0u8; 512 * 2 * 3];
                p.shared().render(&mut [OutBuf { data: &mut data, channels: 2, format: OutFormat::I24Packed }]);
                payload.extend(data.chunks(6).map(|f| f[1]));
            }
            assert!(payload[..1_001].iter().all(|&b| b == 0x69));
            assert!(payload[1_001..1_701].iter().all(|&b| b == 0x96));
        }
    }

    /// Upsampling through the long filter (44.1 kHz tracks on a device at 88.2 kHz): a stage
    /// that holds back up to `startup_frames()` of input and lets its output out in bursts,
    /// through the join, the seek and the ring the rest of the path was built around.
    mod long_filter {
        use super::*;
        use crate::decode::TrackMeta;
        use crate::dsp::upsample::FilterKind;

        const SRC: u32 = 44_100;
        const DEV: u32 = 88_200;
        /// 10 ms at 88.2 kHz.
        const FADE: usize = 882;

        fn spec(taps: usize) -> FilterSpec {
            FilterSpec { kind: FilterKind::Linear, taps }
        }

        /// Frames `from..from + frames` of one stereo sine (997 Hz and 19 kHz).
        fn sine(from: usize, frames: usize) -> Arc<Track> {
            let samples: Vec<f32> = (from..from + frames)
                .flat_map(|i| {
                    let t = i as f64 / SRC as f64;
                    let v = 0.3 * (2.0 * std::f64::consts::PI * 997.0 * t).sin() + 0.2 * (2.0 * std::f64::consts::PI * 19_000.0 * t).sin();
                    [v as f32, -v as f32]
                })
                .collect();
            Arc::new(Track::from_samples(SRC, 2, Some(24), &samples, TrackMeta::default()))
        }

        fn opts(filter: Option<FilterSpec>, fades: bool) -> PlayOptions {
            let dsp = DspSettings { upsample: Upsample::UpTo(DEV as f64), upsample_filter: filter, ..Default::default() };
            PlayOptions { dsp, fades, ..Default::default() }
        }

        fn plan(start_frame: usize) -> Plan {
            Plan { target: DEV as f64, start_frame, lossy: None, resampled: true, processing: true, dop: false, encode: None, route: stereo_route() }
        }

        fn start(track: Arc<Track>, filter: Option<FilterSpec>, start_frame: usize, fades: bool) -> Playback {
            Playback::new(track, &opts(filter, fades), &plan(start_frame), DEV as f64).unwrap()
        }

        /// One callback of 512 stereo F32 frames, once the ring can serve it (or has nothing
        /// more coming); returns the left channel.
        fn callback(p: &Playback, wait: bool) -> Vec<f32> {
            let rs = p.shared().ring.as_ref().unwrap();
            let deadline = Instant::now() + Duration::from_secs(20);
            while wait && rs.ring.available() < 512 * 2 && !rs.render_done.load(Ordering::Acquire) {
                assert!(Instant::now() < deadline, "the render thread stalled");
                std::thread::sleep(Duration::from_millis(1));
            }
            let mut data = vec![0u8; 512 * 8];
            p.shared().render(&mut [OutBuf { data: &mut data, channels: 2, format: OutFormat::F32 }]);
            data.chunks_exact(8).map(|f| f32::from_le_bytes(f[..4].try_into().unwrap())).collect()
        }

        fn worst(a: &[f32], b: &[f32]) -> f32 {
            a.iter().zip(b).fold(0f32, |m, (x, y)| m.max((x - y).abs()))
        }

        /// Two tracks cut from one sine play exactly as the sine as one track, and the heard
        /// track changes on the very frame the second begins.
        fn join_through(taps: usize, a_frames: usize, b_frames: usize) {
            let whole = start(sine(0, a_frames + b_frames), Some(spec(taps)), 0, true);
            let total = 2 * (a_frames + b_frames);
            let mut want = Vec::new();
            while want.len() < total {
                want.extend(callback(&whole, true));
            }
            drop(whole);

            let (a, b) = (sine(0, a_frames), sine(a_frames, b_frames));
            let p = start(a.clone(), Some(spec(taps)), 0, true);
            assert!(p.queue_next(b.clone()), "lined up before the render thread reaches A's end");
            let mut out = Vec::new();
            while out.len() < total {
                out.extend(callback(&p, true));
                let heard_b = Arc::ptr_eq(&p.heard(), &b);
                assert_eq!(heard_b, out.len() >= 2 * a_frames, "at {}", out.len());
                if heard_b {
                    let at = (out.len() - 2 * a_frames) as f64 / DEV as f64;
                    assert!((p.position_secs() - at.min(p.duration_secs())).abs() < 1e-6);
                }
            }
            let err = worst(&out[..total], &want[..total]);
            let load = p.load().unwrap();
            println!("join through Linear {taps}: largest difference from one track {err:e}, load {:.4}, underruns {}", load, p.underruns());
            assert!(err <= 1e-6, "differs from one track by {err}");
            assert_eq!(p.switches(), 1);
            assert_eq!(p.underruns(), 0);
            assert!(load > 0.0 && load < 1.0, "load {load}");
            while !p.is_finished() {
                callback(&p, true);
            }
        }

        #[test]
        fn a_join_through_the_long_filter_is_seamless() {
            join_through(65_536, 3 * SRC as usize + 777, 2 * SRC as usize);
        }

        /// The same with 2^20 taps (6.3 s of input held back before the first output):
        /// `cargo test --release -p hifi-engine -- --ignored join_through_the_longest`
        #[test]
        #[ignore]
        fn a_join_through_the_longest_filter_is_seamless() {
            join_through(1 << 20, 10 * SRC as usize + 777, 3 * SRC as usize);
        }

        /// After a seek the chain starts over at the new frame: what comes out (once it has
        /// faded in) is what a playback started there plays.
        #[test]
        fn a_seek_lands_where_a_fresh_start_would() {
            let track = sine(0, 5 * SRC as usize);
            let p = start(track.clone(), Some(spec(65_536)), 0, true);
            for _ in 0..200 {
                callback(&p, true);
            }
            let rs = p.shared().ring.as_ref().unwrap();
            let generation = rs.flush_gen.load(Ordering::Acquire);
            assert!(p.seek(3.0));
            // The render thread takes the seek and waits for the callback to drop the ring,
            // which it does once the old sound has faded out.
            let deadline = Instant::now() + Duration::from_secs(5);
            while rs.flush_gen.load(Ordering::Acquire) == generation {
                assert!(Instant::now() < deadline);
                std::thread::sleep(Duration::from_millis(1));
            }
            while rs.flush_ack.load(Ordering::Acquire) != rs.flush_gen.load(Ordering::Acquire) {
                callback(&p, false);
            }
            let mut after = Vec::new();
            while after.len() < DEV as usize {
                after.extend(callback(&p, true));
            }
            let fresh = start(track, Some(spec(65_536)), 3 * SRC as usize, true);
            let mut want = Vec::new();
            while want.len() < DEV as usize {
                want.extend(callback(&fresh, true));
            }
            let (fading, settled) = (worst(&after[..FADE], &want[..FADE]), worst(&after[FADE..], &want[FADE..]));
            println!("seek through Linear 65536: vs a fresh start there, largest difference {fading:e} in the fade-in, {settled:e} after");
            assert!(settled <= 1e-6, "lands elsewhere: {settled}");
            assert!((p.position_secs() - (3.0 + DEV as f64 / DEV as f64)).abs() < 0.02, "at {}", p.position_secs());
            assert_eq!(p.underruns(), 0);
        }

        #[test]
        fn load_is_measured_on_the_processed_path_only() {
            for (filter, name) in [(Some(spec(65_536)), "Linear 65536"), (Some(spec(1 << 20)), "Linear 2^20"), (None, "standard")] {
                let p = start(sine(0, 4 * SRC as usize), filter, 0, false);
                while !p.is_finished() {
                    callback(&p, true);
                }
                let load = p.load().unwrap();
                println!("44.1 → 88.2 kHz stereo, {name}: load {load:.4} ({:.0}× real time)", 1.0 / load);
                assert!(load > 0.0 && load < 1.0, "{name}: {load}");
            }
            let plan = Plan { target: SRC as f64, start_frame: 0, lossy: None, resampled: false, processing: false, dop: false, encode: None, route: stereo_route() };
            let direct = Playback::new(sine(0, 1_000), &PlayOptions::default(), &plan, SRC as f64).unwrap();
            assert_eq!(direct.load(), None);
        }

        #[test]
        fn the_signal_path_names_the_filter_only_when_it_runs() {
            let track = sine(0, 1_000);
            let path = |filter: Option<FilterSpec>, upsample: Upsample, device: f64, processing: bool| {
                let dsp = DspSettings { upsample, upsample_filter: filter, ..Default::default() };
                let opts = PlayOptions { dsp, ..Default::default() };
                let plan = Plan { target: device, processing, resampled: device != SRC as f64, ..plan(0) };
                signal_path(&track, &opts, &plan, device, None, OutFormat::F32, true, Transport::Usb).upsample_filter
            };
            let up = Upsample::UpTo(384_000.0);
            assert_eq!(path(Some(spec(65_536)), up, 352_800.0, true), Some(spec(65_536)));
            // As built: rounded up to a power of two.
            assert_eq!(path(Some(spec(50_000)), up, 88_200.0, true), Some(spec(65_536)));
            // The device settled below twice the source rate, or at it.
            assert_eq!(path(Some(spec(65_536)), up, 48_000.0, true), None);
            assert_eq!(path(Some(spec(65_536)), up, 44_100.0, false), None);
            // Upsampling off (resampling only because the DAC needs it), or no filter chosen.
            assert_eq!(path(Some(spec(65_536)), Upsample::Off, 88_200.0, true), None);
            assert_eq!(path(None, up, 88_200.0, true), None);
            // A track joining on keeps it.
            let dsp = DspSettings { upsample: up, upsample_filter: Some(spec(65_536)), ..Default::default() };
            let full = signal_path(&track, &PlayOptions { dsp, ..Default::default() }, &plan(0), 88_200.0, None, OutFormat::F32, true, Transport::Usb);
            assert_eq!(full.for_next(&sine(0, 500)).upsample_filter, Some(spec(65_536)));
        }
    }

    /// PCM encoded to DSD on the render thread and sent as DoP, pulled as a device would pull
    /// it: the markers, what the words decode to, and what runs ahead of the encoder (the EQ,
    /// the level, the fade-in), through pauses, seeks, dropouts and joins.
    mod dsd_out {
        use super::*;
        use crate::decode::TrackMeta;
        use crate::dsd::{Converter, kaiser_beta, kaiser_lowpass};
        use crate::dsp::dsd_encode::{DsdRate, LEVEL, ModOrder};
        use crate::dsp::eq::{Band, FilterKind};
        use crate::dsp::loudness::{Basis, Level, LevelMode, LevelSettings};
        use std::f64::consts::PI;

        pub(super) const DSD64_5: DsdOut = DsdOut { rate: DsdRate::Dsd64, order: ModOrder::Fifth };
        pub(super) const DSD64_7: DsdOut = DsdOut { rate: DsdRate::Dsd64, order: ModOrder::Seventh };
        /// DSD64's wire rate, in frames per second.
        const WIRE: usize = 176_400;
        /// What the converter (`crate::dsd::Converter`) puts out for every DSD rate of the
        /// 44.1 kHz family.
        const DECODED: f64 = 176_400.0;

        /// Stereo at `fs`: `left` Hz on the left, `right` Hz on the right (0 Hz: a steady
        /// level), both at `amp`; frames `from..from + frames` of the signal.
        pub(super) fn tones(fs: u32, left: f64, right: f64, amp: f64, from: usize, frames: usize) -> Arc<Track> {
            let wave = |f: f64, i: usize| if f == 0.0 { amp } else { amp * (2.0 * PI * f * i as f64 / fs as f64).sin() };
            let samples: Vec<f32> = (from..from + frames).flat_map(|i| [wave(left, i) as f32, wave(right, i) as f32]).collect();
            Arc::new(Track::from_samples(fs, 2, Some(24), &samples, TrackMeta::default()))
        }

        pub(super) fn opts(out: DsdOut, fades: bool) -> PlayOptions {
            PlayOptions { dsp: DspSettings { dsd_out: Some(out), ..Default::default() }, fades, ..Default::default() }
        }

        /// A 48 kHz-family source is encoded too: 96 → 176.4 kHz takes 147 phases, well
        /// within the resampler's limit, so DSD64 plans and starts at its wire rate.
        #[test]
        fn a_96k_source_is_encoded_too() {
            let t = tones(96_000, 1000.0, 1000.0, 0.5, 0, 9_600);
            assert_eq!(crate::dsp::resample::phases(96_000, 176_400), 147);
            let o = opts(DSD64_7, true);
            let p = plan(&t, &o, &dac_rates(), "DAC", true, &crate::channels::default_layout(2)).unwrap();
            assert_eq!((p.encode, p.target, p.dop, p.processing, p.resampled), (Some(DSD64_7), 176_400.0, true, true, true));
            assert!(Playback::new(t, &o, &p, 176_400.0).is_ok());
        }

        /// A DAC with the usual PCM rates, the DoP wire rates among them.
        fn dac_rates() -> Vec<RateRange> {
            [44_100.0, 48_000.0, 88_200.0, 96_000.0, 176_400.0, 192_000.0, 352_800.0, 384_000.0, 705_600.0, 768_000.0].map(RateRange::exact).to_vec()
        }

        /// Planned as a backend plans it, on a DAC that takes DoP at the wire rate, and started
        /// at that rate.
        pub(super) fn start(track: Arc<Track>, opts: &PlayOptions) -> Playback {
            let out = opts.dsp.dsd_out.unwrap();
            let plan = plan(&track, opts, &dac_rates(), "DAC", true, &crate::channels::default_layout(2)).unwrap();
            assert_eq!(plan.encode, Some(out));
            Playback::new(track, opts, &plan, out.rate.wire_rate() as f64).unwrap()
        }

        /// The 24-bit DoP word a DAC reads back from one sample of `format`.
        pub(super) fn word(bytes: &[u8], format: OutFormat) -> u32 {
            match format {
                OutFormat::I24Packed => u32::from_le_bytes([bytes[0], bytes[1], bytes[2], 0]),
                OutFormat::I32 { bits: 32 } => u32::from_le_bytes(bytes.try_into().unwrap()) >> 8,
                OutFormat::I32 { .. } => u32::from_le_bytes(bytes.try_into().unwrap()) & 0xFF_FFFF,
                OutFormat::F32 => ((f32::from_le_bytes(bytes.try_into().unwrap()) as f64 * 8_388_608.0).round() as i32 as u32) & 0xFF_FFFF,
                OutFormat::I16 => unreachable!("DoP never goes out in 16 bits"),
            }
        }

        fn marker(w: u32) -> u8 {
            (w >> 16) as u8
        }

        pub(super) fn payload(w: u32) -> u16 {
            w as u16
        }

        /// One callback of `frames` stereo frames in `format`: each frame's DoP word per channel.
        fn callback(p: &Playback, frames: usize, format: OutFormat) -> Vec<[u32; 2]> {
            let b = format.bytes();
            let mut data = vec![0u8; frames * 2 * b];
            p.shared().render(&mut [OutBuf { data: &mut data, channels: 2, format }]);
            data.chunks_exact(2 * b).map(|f| [0, 1].map(|c| word(&f[c * b..(c + 1) * b], format))).collect()
        }

        /// Until the ring can serve a callback of 512 frames, or has nothing more coming.
        pub(super) fn wait(p: &Playback) {
            let rs = p.shared().ring.as_ref().unwrap();
            let deadline = Instant::now() + Duration::from_secs(20);
            while rs.ring.available() < 512 * 2 && !rs.render_done.load(Ordering::Acquire) {
                assert!(Instant::now() < deadline, "the render thread stalled");
                std::thread::sleep(Duration::from_millis(1));
            }
        }

        /// Callbacks of 512 frames, each once the ring can serve it, as a device's clock asks.
        fn pull(p: &Playback, frames: usize, format: OutFormat) -> Vec<[u32; 2]> {
            let mut out = Vec::new();
            while out.len() < frames {
                wait(p);
                out.extend(callback(p, 512, format));
            }
            out
        }

        fn pull_all(p: &Playback, format: OutFormat) -> Vec<[u32; 2]> {
            let mut out = Vec::new();
            while !p.is_finished() {
                wait(p);
                out.extend(callback(p, 512, format));
            }
            out
        }

        /// Pins today's DoP words for PCM encoded to DSD (the render thread's modulator, the
        /// callback's markers), before native DSD is added beside them: two seconds of tones
        /// in both 24-bit-capable formats, pulled as a device does, digested.
        #[test]
        fn encoded_dop_words_are_pinned() {
            let mut got = Vec::new();
            for (out, format) in [(DSD64_7, OutFormat::I32 { bits: 32 }), (DSD64_5, OutFormat::I24Packed)] {
                let p = start(tones(44_100, 1000.0, 3000.0, 0.5, 0, 2 * 44_100), &opts(out, true));
                let mut h = 0xcbf2_9ce4_8422_2325u64;
                for f in pull_all(&p, format) {
                    for w in f {
                        for &b in &w.to_le_bytes() {
                            h ^= u64::from(b);
                            h = h.wrapping_mul(0x0100_0000_01b3);
                        }
                    }
                }
                got.push(h);
            }
            const PINNED: [u64; 2] = [0xbaf0_98df_3358_d0f3, 0xf981_e25a_c862_08e9];
            // The tones and the modulator's design go through libm (`sin`, `exp`...), whose
            // last bit differs between platforms and can flip a quantizer decision: these
            // goldens hold on the Mac they were made on. The framing is checked everywhere by
            // the marker tests in this module.
            if super::wire_pins::MADE_ON_THIS_HOST {
                assert_eq!(got, PINNED, "today's encoded DoP changed: {got:#018x?}");
            }
        }

        /// The payloads through the DSD → PCM converter (what a DSD file plays as), per channel
        /// at [`DECODED`].
        fn decode(frames: &[[u32; 2]], rate: DsdRate) -> [Vec<f64>; 2] {
            let runs: Vec<Vec<u8>> = (0..2).map(|c| frames.iter().flat_map(|f| payload(f[c]).to_be_bytes()).collect()).collect();
            let mut conv = Converter::new(rate.hz(), 2).unwrap();
            let mut pcm = Vec::new();
            conv.process(&runs, &mut pcm);
            [0, 1].map(|c| pcm.iter().skip(c).step_by(2).map(|&v| v as f64).collect())
        }

        /// `len` samples of `x` low-passed at 20 kHz (DSD's shaped noise is above), the first
        /// centred on sample `from + 255`.
        fn audio_band(x: &[f64], from: usize, len: usize) -> Vec<f64> {
            let lp = kaiser_lowpass(511, 20_000.0 / DECODED, kaiser_beta(120.0));
            (from..from + len).map(|i| lp.iter().enumerate().map(|(k, g)| g * x[i + k]).sum()).collect()
        }

        /// Amplitude of `freq` in `x` (least-squares sinusoid) and the RMS of everything else.
        fn tone_and_residual(x: &[f64], freq: f64) -> (f64, f64) {
            let w = |i: usize| 2.0 * PI * freq * i as f64 / DECODED;
            let (re, im) = x.iter().enumerate().fold((0.0, 0.0), |(a, b), (i, v)| (a + v * w(i).cos(), b + v * w(i).sin()));
            let (re, im) = (2.0 * re / x.len() as f64, 2.0 * im / x.len() as f64);
            let resid = x.iter().enumerate().map(|(i, v)| (v - re * w(i).cos() - im * w(i).sin()).powi(2)).sum::<f64>() / x.len() as f64;
            ((re * re + im * im).sqrt(), resid.sqrt())
        }

        /// The amplitude of `freq` in `secs` (a whole number of its cycles) of decoded audio
        /// from `at` seconds, and how far down (dB) the rest of the audio band is.
        fn measure(decoded: &[f64], at: f64, secs: f64, freq: f64) -> (f64, f64) {
            let x = audio_band(decoded, (at * DECODED) as usize, (secs * DECODED) as usize);
            let (amp, resid) = tone_and_residual(&x, freq);
            (amp, 20.0 * (amp / resid).log10())
        }

        /// A PCM amplitude once encoded and decoded: PCM full scale is modulation depth `LEVEL`,
        /// which the converter scales by `PCM_GAIN`.
        fn decoded_amp(pcm: f64) -> f64 {
            pcm * LEVEL * PCM_GAIN
        }

        /// A lead-in on PCM encoded to DSD: the idle pattern under the markers, which run on
        /// into the encoded music, and nothing taken from the ring.
        #[test]
        fn lead_in_keeps_the_markers() {
            let fmt = OutFormat::I32 { bits: 32 };
            let p = start(tones(44_100, 1000.0, 1000.0, 0.5, 0, 44_100), &opts(DSD64_7, false));
            let rs = p.shared().ring.as_ref().unwrap();
            wait(&p);
            let queued = rs.ring.available();
            let mut data = vec![0u8; 333 * 2 * fmt.bytes()];
            p.shared().render_idle(&mut [OutBuf { data: &mut data, channels: 2, format: fmt }]);
            assert!(rs.ring.available() >= queued, "the lead-in took from the ring");
            let b = fmt.bytes();
            let mut all: Vec<[u32; 2]> = data.chunks_exact(2 * b).map(|f| [0, 1].map(|c| word(&f[c * b..(c + 1) * b], fmt))).collect();
            assert!(all.iter().flatten().all(|&w| payload(w) == DOP_IDLE));
            all.extend(pull(&p, 2_048, fmt));
            assert_eq!(marker(all[0][0]), 0x05);
            for (i, f) in all.iter().enumerate() {
                assert_eq!(marker(f[0]), marker(f[1]), "frame {i}: the channels' markers differ");
                assert_eq!(marker(f[0]), if i % 2 == 0 { 0x05 } else { 0xFA }, "frame {i}: the alternation breaks");
            }
            assert!(all[333..].iter().any(|f| payload(f[0]) != DOP_IDLE), "music after the lead-in");
        }

        /// The markers alternate on every frame, both channels alike, for the whole life of a
        /// playback: its start, a pause, the resume, a seek, a dropout, a join, the end and
        /// after it. Paused and after the end, the payload is the idle pattern.
        #[test]
        fn the_markers_never_break() {
            let fmt = OutFormat::I32 { bits: 32 };
            let a_frames = 6 * 44_100 + 333;
            let a = tones(44_100, 1000.0, 3000.0, 0.5, 0, a_frames);
            let b = tones(44_100, 1000.0, 3000.0, 0.5, a_frames, 44_100 / 3);
            let p = start(a.clone(), &opts(DSD64_7, true));
            assert!(p.queue_next(b.clone()));
            // No blind switch, and no fade to wait for: no level can change after the modulator.
            assert!(!p.swap(a));
            let rs = p.shared().ring.as_ref().unwrap();
            let mut all = pull(&p, 10_000, fmt);
            p.set_paused(true);
            let paused: Vec<_> = (0..5).flat_map(|_| callback(&p, 512, fmt)).collect();
            assert!(paused.iter().flatten().all(|&w| payload(w) == DOP_IDLE), "paused: the idle pattern");
            all.extend(paused);
            p.fade_out();
            p.set_paused(false);
            all.extend(pull(&p, 5_000, fmt));
            let generation = rs.flush_gen.load(Ordering::Acquire);
            assert!(p.seek(0.5));
            let deadline = Instant::now() + Duration::from_secs(5);
            while rs.flush_gen.load(Ordering::Acquire) == generation {
                assert!(Instant::now() < deadline, "the render thread never took the seek up");
                std::thread::sleep(Duration::from_millis(1));
            }
            all.extend(pull(&p, 4_096, fmt));
            // A device asking far faster than the render thread runs: the ring runs dry.
            let before = p.underruns();
            while p.underruns() == before {
                assert!(Instant::now() < deadline + Duration::from_secs(10), "the ring never ran dry");
                assert!(!p.is_finished(), "ran to the end without a dropout");
                all.extend(callback(&p, 16_384, fmt));
            }
            // Then on to the end, through the join.
            all.extend(pull_all(&p, fmt));
            assert_eq!(p.switches(), 1);
            assert!(Arc::ptr_eq(&p.heard(), &b));
            let after: Vec<_> = (0..4).flat_map(|_| callback(&p, 512, fmt)).collect();
            assert!(after.iter().flatten().all(|&w| payload(w) == DOP_IDLE), "after the end: the idle pattern");
            all.extend(after);
            println!("{} frames, {} dropouts: markers checked on every one", all.len(), p.underruns());
            assert_eq!(marker(all[0][0]), 0x05);
            for (i, f) in all.iter().enumerate() {
                assert_eq!(marker(f[0]), marker(f[1]), "frame {i}: the channels' markers differ");
                assert_eq!(marker(f[0]), if i % 2 == 0 { 0x05 } else { 0xFA }, "frame {i}: the alternation breaks");
            }
        }

        /// 1 kHz on the left and 3 kHz on the right at half scale, from `fs` through the
        /// playback, decoded: each at its own level, the rest of the audio band 90 dB down.
        fn round_trip(fs: u32, out: DsdOut, format: OutFormat) {
            let frames = fs as usize / 2;
            let p = start(tones(fs, 1000.0, 3000.0, 0.5, 0, frames), &opts(out, true));
            // The meters show the PCM level that went into the encoder: the tone's 0.5, read
            // from the bit density over 256-bit windows (a rough estimate, the shaped noise in).
            let wire = out.rate.wire_rate() as usize;
            let mut pulled = pull(&p, wire / 10, format);
            p.take_meter();
            pulled.extend(pull(&p, wire / 5, format));
            let meter = p.take_meter();
            println!("meter on a 0.5 tone: {meter:?}");
            assert!(meter.iter().all(|m| (m / 0.5 - 1.0).abs() <= 0.15), "meter {meter:?}");
            pulled.extend(pull_all(&p, format));
            let decoded = decode(&pulled, out.rate);
            // All the music, then the encoder's delay and 2 ms more of coded silence.
            let wire = out.rate.wire_rate() as f64;
            let words = p.shared().ring.as_ref().unwrap().played.load(Ordering::Relaxed) as usize;
            let music = (frames as f64 * wire / fs as f64).round() as usize;
            let end = Encoder::new(out, 2).latency_frames() + (wire * 0.002).ceil() as usize;
            assert!(words >= music + end, "{words} words for {music} frames of music");
            let want = decoded_amp(0.5);
            for (c, f) in [(0, 1000.0), (1, 3000.0)] {
                let (amp, down) = measure(&decoded[c], 0.1, 0.2, f);
                println!(
                    "{} kHz → DSD{}/{} ({format:?}), ch{c}: amplitude {amp:.6} (want {want:.6}, {:+.3} %), residual {down:.1} dB down",
                    fs as f64 / 1000.0,
                    out.rate.multiple(),
                    out.order.get(),
                    100.0 * (amp / want - 1.0)
                );
                assert!((amp / want - 1.0).abs() <= 0.005, "ch{c}: amplitude {amp}, want {want}");
                assert!(down >= 90.0, "ch{c}: residual only {down:.1} dB down");
            }
            assert_eq!(p.underruns(), 0);
        }

        #[test]
        fn the_words_decode_to_the_source() {
            round_trip(44_100, DSD64_7, OutFormat::I32 { bits: 32 });
            round_trip(44_100, DSD64_5, OutFormat::I24Packed);
            round_trip(48_000, DSD64_7, OutFormat::F32);
            round_trip(176_400, DSD64_5, OutFormat::I32 { bits: 24 });
        }

        /// The same at DSD128 and DSD256:
        /// `cargo test --release -p hifi-engine -- --ignored decode_to_the_source_at_every --nocapture`
        #[test]
        #[ignore]
        fn the_words_decode_to_the_source_at_every_rate() {
            for rate in [DsdRate::Dsd128, DsdRate::Dsd256] {
                for order in ModOrder::ALL {
                    round_trip(44_100, DsdOut { rate, order }, OutFormat::I32 { bits: 32 });
                    round_trip(96_000, DsdOut { rate, order }, OutFormat::I24Packed);
                }
            }
        }

        /// The equaliser runs ahead of the modulator: a +6 dB peak at 1 kHz doubles the decoded
        /// tone, and an edit is heard once what was in the ring has played (about half a second).
        #[test]
        fn the_eq_runs_ahead_of_the_modulator_and_takes_edits() {
            let fmt = OutFormat::I24Packed;
            let eq = |gain: f64| EqPreset { phase: Phase::Minimum, bands: vec![Band { kind: FilterKind::Peak, freq: 1000.0, gain, q: 1.0, ..Default::default() }], ..Default::default() };
            let mut o = opts(DSD64_7, true);
            o.dsp.eq = Some(eq(6.0));
            let p = start(tones(44_100, 1000.0, 1000.0, 0.25, 0, 3 * 44_100), &o);
            let mut all = pull(&p, WIRE, fmt);
            assert!(p.update_eq(&eq(0.0), false));
            all.extend(pull_all(&p, fmt));
            let decoded = decode(&all, DsdRate::Dsd64);
            let flat = decoded_amp(0.25);
            let (boosted, _) = measure(&decoded[0], 0.5, 0.2, 1000.0);
            let want = flat * 10f64.powf(6.0 / 20.0);
            // A second after the edit was made: well after the ring and the EQ's crossfade.
            let (after, down) = measure(&decoded[0], 2.0, 0.2, 1000.0);
            let load = p.load().unwrap();
            println!("+6 dB at 1 kHz: {boosted:.6} (want {want:.6}, {:+.3} %); edited to 0 dB: {after:.6} (want {flat:.6}, {:+.3} %, residual {down:.1} dB down); peak {:?}, load {load:.4}", 100.0 * (boosted / want - 1.0), 100.0 * (after / flat - 1.0), p.output_peak());
            assert!((boosted / want - 1.0).abs() <= 0.005, "boosted {boosted}, want {want}");
            assert!((after / flat - 1.0).abs() <= 0.005 && down >= 90.0, "after the edit {after}, want {flat}");
            assert!(p.output_peak().is_some_and(|pk| (pk - 0.5).abs() < 0.01), "peak {:?}", p.output_peak());
            assert!(load > 0.0 && load < 1.0, "load {load}");
        }

        /// Volume levelling: the track's gain applies ahead of the modulator.
        #[test]
        fn the_track_level_applies_ahead_of_the_modulator() {
            let mut o = opts(DSD64_5, true);
            o.dsp.level = LevelSettings { mode: LevelMode::Track, headroom: false };
            let t = tones(44_100, 1000.0, 3000.0, 0.5, 0, 22_050);
            t.set_level(Some(Level { gain: 0.5, basis: Basis::Track, limited: false }));
            let p = start(t, &o);
            let decoded = decode(&pull_all(&p, OutFormat::F32), DsdRate::Dsd64);
            let want = decoded_amp(0.25);
            for (c, f) in [(0, 1000.0), (1, 3000.0)] {
                let (amp, _) = measure(&decoded[c], 0.1, 0.2, f);
                println!("at a gain of 0.5, ch{c}: {amp:.6} (want {want:.6}, {:+.3} %)", 100.0 * (amp / want - 1.0));
                assert!((amp / want - 1.0).abs() <= 0.005, "ch{c}: {amp}, want {want}");
            }
        }

        /// Two tracks cut from one stereo sine, joined: across the join the decoded signal is as
        /// clean as in the middle of a track (the encoder's state runs on), the heard track
        /// changes on the frame the second begins, and the position follows the wire frames.
        #[test]
        fn a_join_runs_on_through_the_encoder() {
            let fmt = OutFormat::I24Packed;
            // Longer than the ring, so B is lined up before the render thread reaches A's end.
            let a_frames = 44_100 + 777;
            let (a, b) = (tones(44_100, 1000.0, 3000.0, 0.5, 0, a_frames), tones(44_100, 1000.0, 3000.0, 0.5, a_frames, 44_100));
            let p = start(a, &opts(DSD64_7, true));
            assert!(p.queue_next(b.clone()));
            // 44.1 → 176.4 kHz: four wire frames per source frame.
            let (join, total) = (4 * a_frames, 4 * (a_frames + 44_100));
            let mut all = Vec::new();
            while !p.is_finished() {
                wait(&p);
                all.extend(callback(&p, 512, fmt));
                let heard_b = Arc::ptr_eq(&p.heard(), &b);
                assert_eq!(heard_b, all.len() >= join, "at {}", all.len());
                if all.len() <= total {
                    let at = if heard_b { all.len() - join } else { all.len() };
                    assert!((p.position_secs() - at as f64 / WIRE as f64).abs() < 1e-6, "at {}: {}", all.len(), p.position_secs());
                }
            }
            assert_eq!(p.switches(), 1);
            assert_eq!(p.underruns(), 0);
            let decoded = decode(&all, DsdRate::Dsd64);
            let at_join = join as f64 / DECODED;
            for (c, f) in [(0, 1000.0), (1, 3000.0)] {
                let (_, middle) = measure(&decoded[c], 0.3, 0.2, f);
                let (amp, across) = measure(&decoded[c], at_join - 0.1, 0.2, f);
                println!("ch{c}: residual {middle:.1} dB down in the middle of A, {across:.1} dB down across the join; amplitude there {amp:.6}");
                assert!(across >= 90.0 && across >= middle - 3.0, "ch{c}: across the join {across:.1} dB, in the middle {middle:.1} dB");
                assert!((amp / decoded_amp(0.5) - 1.0).abs() <= 0.005);
            }
            let load = p.load().unwrap();
            println!("load {load:.4} ({:.0}× real time)", 1.0 / load);
            assert!(load > 0.0 && load < 1.0, "load {load}");
        }

        /// The decoded rise of a steady level from the start of `frames`: how long (ms) it takes
        /// from 10 % to 90 % of `full`, and where it settles.
        fn rise(frames: &[[u32; 2]], full: f64) -> (f64, f64) {
            let decoded = decode(frames, DsdRate::Dsd64);
            let y = audio_band(&decoded[0], 0, decoded[0].len() - 511);
            let first = |level: f64| y.iter().position(|&v| v >= level * full).expect("never gets there") as f64;
            let settled = y[y.len() - 1_000..].iter().sum::<f64>() / 1_000.0;
            ((first(0.9) - first(0.1)) / DECODED * 1000.0, settled / full)
        }

        /// Seek, let the callback drop what was queued, and pull what comes after.
        fn seek(p: &Playback, secs: f64, fmt: OutFormat) -> Vec<[u32; 2]> {
            let rs = p.shared().ring.as_ref().unwrap();
            let generation = rs.flush_gen.load(Ordering::Acquire);
            assert!(p.seek(secs));
            let deadline = Instant::now() + Duration::from_secs(5);
            while rs.flush_gen.load(Ordering::Acquire) == generation {
                assert!(Instant::now() < deadline, "the render thread never took the seek up");
                std::thread::sleep(Duration::from_millis(1));
            }
            // The flush, then the new place from its first frame.
            let mut out = callback(p, 512, fmt);
            out.extend(pull(p, 8_192, fmt));
            out
        }

        /// With fades on, what a seek lands in the middle of comes up over 10 ms (the half
        /// cosine: 10 → 90 % in 5.9 ms) ahead of the encoder; a seek to the top, a playback
        /// with fades off, starts at full level; one started in the middle fades in.
        #[test]
        fn a_seek_into_the_middle_fades_in_ahead_of_the_encoder() {
            let fmt = OutFormat::F32;
            // A steady level: the fade shows as its own shape.
            let track = tones(44_100, 0.0, 0.0, 0.5, 0, 3 * 44_100);
            let full = decoded_amp(0.5);
            // 10 → 90 % of a half cosine over T: T·(acos(−0.8) − acos(0.8))/π.
            let shape = 10.0 * ((-0.8f64).acos() - 0.8f64.acos()) / PI;
            let p = start(track.clone(), &opts(DSD64_7, true));
            pull(&p, 20_000, fmt);
            let (middle, level) = rise(&seek(&p, 1.0, fmt), full);
            println!("seek to 1 s: 10 → 90 % in {middle:.3} ms (a 10 ms half cosine: {shape:.3}), then {level:.5} of full");
            assert!((middle - shape).abs() < 0.3, "{middle} ms");
            assert!((level - 1.0).abs() < 0.005, "settles at {level}");
            let (top, level) = rise(&seek(&p, 0.0, fmt), full);
            println!("seek to the top: 10 → 90 % in {top:.3} ms");
            assert!(top < 0.3 && (level - 1.0).abs() < 0.005, "{top} ms, settles at {level}");
            drop(p);

            let plain = start(track.clone(), &opts(DSD64_7, false));
            pull(&plain, 20_000, fmt);
            let (off, _) = rise(&seek(&plain, 1.0, fmt), full);
            println!("fades off: 10 → 90 % in {off:.3} ms");
            assert!(off < 0.3, "{off} ms");
            drop(plain);

            let o = PlayOptions { start_at: 1.0, ..opts(DSD64_7, true) };
            let mid = start(track, &o);
            let (picked_up, _) = rise(&pull(&mid, 8_192, fmt), full);
            println!("started at 1 s: 10 → 90 % in {picked_up:.3} ms");
            assert!((picked_up - shape).abs() < 0.3, "{picked_up} ms");
        }

        /// Planned only where the device can take it, and otherwise exactly as if it weren't
        /// asked for; where it is, to the wire rate whatever "upsample to" says, through the
        /// chosen long filter, and never called bit-perfect.
        #[test]
        fn planned_only_where_the_device_takes_it() {
            let speakers = crate::channels::default_layout(2);
            let pcm = tones(44_100, 1000.0, 1000.0, 0.5, 0, 4_410);
            let spec = FilterSpec { kind: crate::dsp::upsample::FilterKind::Linear, taps: 65_536 };
            let physical = StreamFormat { sample_rate: 176_400.0, bits: 24, float: false, channels: 2, non_mixable: true };
            let with = |upsample: Upsample, exclusive: bool| PlayOptions {
                exclusive,
                dsp: DspSettings { upsample, upsample_filter: Some(spec), dsd_out: Some(DSD64_7), ..Default::default() },
                ..Default::default()
            };
            let without = |o: &PlayOptions| PlayOptions { dsp: DspSettings { dsd_out: None, ..o.dsp.clone() }, ..o.clone() };
            let fields = |p: &Plan| (p.target, p.start_frame, p.lossy, p.resampled, p.processing, p.dop, p.encode, p.route.clone());
            let only_44k = vec![RateRange::exact(44_100.0), RateRange::exact(96_000.0)];
            let only_88k = vec![RateRange::exact(88_200.0)];
            let cases = [
                ("shared mode", with(Upsample::Off, false), true, dac_rates()),
                ("no DoP", with(Upsample::Off, true), false, dac_rates()),
                ("no wire rate", with(Upsample::Off, true), true, only_44k),
                // Resampled to twice the source rate, the long filter chosen: still the standard
                // one, as upsampling is off.
                ("no DoP, 88.2 kHz only", with(Upsample::Off, true), false, only_88k),
            ];
            for (name, o, dop_ok, rates) in cases {
                let p = plan(&pcm, &o, &rates, "DAC", dop_ok, &speakers).unwrap();
                assert_eq!(p.encode, None, "{name}");
                assert_eq!(fields(&p), fields(&plan(&pcm, &without(&o), &rates, "DAC", dop_ok, &speakers).unwrap()), "{name}");
                let path = signal_path(&pcm, &o, &p, p.target, Some(physical), OutFormat::I24Packed, o.exclusive, Transport::Usb);
                let plain = signal_path(&pcm, &without(&o), &p, p.target, Some(physical), OutFormat::I24Packed, o.exclusive, Transport::Usb);
                assert_eq!(path.dsd_out, None, "{name}");
                assert_eq!(path.upsample_filter, None, "{name}");
                assert_eq!((path.bit_perfect, path.resampled, path.device_rate), (plain.bit_perfect, plain.resampled, plain.device_rate), "{name}");
            }

            // A DSD track sent straight ignores it.
            let dsd = Track::new_dop(2_822_400, 2, TrackMeta::default(), 1_000);
            dsd.push_dop(&vec![0x69; 4_000]);
            dsd.finish(None);
            let o = with(Upsample::Off, true);
            let p = plan(&dsd, &o, &dac_rates(), "DAC", true, &speakers).unwrap();
            assert!(p.dop && p.encode.is_none() && !p.processing);
            assert_eq!(fields(&p), fields(&plan(&dsd, &without(&o), &dac_rates(), "DAC", true, &speakers).unwrap()));
            let path = signal_path(&dsd, &o, &p, 176_400.0, Some(physical), OutFormat::I24Packed, true, Transport::Usb);
            assert!(path.bit_perfect && path.dsd_out.is_none());
            assert_eq!(wire_dsd_rate(&dsd, &o), Some(2_822_400));

            // Sent natively in a layout not confirmed on this DAC yet: not called bit-perfect
            // until the listener confirms it while it plays; then it is, once.
            let mut native = path.clone();
            let layout = crate::usb_audio::dsd::DsdLayout::U32_BE;
            native.native = Some(NativeWire { layout, dsd: crate::usb_audio::dsd::DsdRate::DSD64, confirmed: false, perfect: path.bit_perfect });
            native.bit_perfect = false;
            assert!(native.confirm_native());
            assert!(native.bit_perfect && native.native.is_some_and(|n| n.confirmed));
            assert!(!native.confirm_native());
            assert!(!path.clone().confirm_native(), "nothing native: nothing to confirm");

            // Where it can: the wire rate, whatever "upsample to" says.
            assert_eq!(wire_dsd_rate(&pcm, &o), Some(2_822_400));
            assert_eq!(wire_dsd_rate(&pcm, &without(&o)), None);
            for upsample in [Upsample::Off, Upsample::UpTo(96_000.0), Upsample::UpTo(768_000.0)] {
                let o = with(upsample, true);
                let p = plan(&pcm, &o, &dac_rates(), "DAC", true, &speakers).unwrap();
                assert_eq!(p.encode, Some(DSD64_7), "{upsample:?}");
                assert!(p.dop && p.processing && p.resampled, "{upsample:?}");
                assert_eq!(p.target, 176_400.0, "{upsample:?}");
                let path = signal_path(&pcm, &o, &p, 176_400.0, Some(physical), OutFormat::I32 { bits: 32 }, true, Transport::Usb);
                assert_eq!(path.dsd_out, Some(DSD64_7));
                assert!(!path.bit_perfect, "{upsample:?}: encoded PCM is never bit-perfect");
                assert_eq!(path.upsample_filter, Some(spec), "{upsample:?}");
                assert_eq!((path.device_rate, path.resampled), (176_400.0, true));
            }
            // A source at the wire rate itself: encoded, not resampled.
            let at_wire = tones(176_400, 1000.0, 1000.0, 0.5, 0, 1_000);
            let p = plan(&at_wire, &with(Upsample::Off, true), &dac_rates(), "DAC", true, &speakers).unwrap();
            assert!(p.encode.is_some() && p.processing && !p.resampled && p.target == 176_400.0);
            // DSD256 at its own wire rate.
            let o = PlayOptions { dsp: DspSettings { dsd_out: Some(DsdOut { rate: DsdRate::Dsd256, order: ModOrder::Fifth }), ..Default::default() }, ..Default::default() };
            assert_eq!(plan(&pcm, &o, &dac_rates(), "DAC", true, &speakers).unwrap().target, 705_600.0);
            // The long filter runs with DSD output whether or not upsampling is on.
            let filtered = DspSettings { upsample_filter: Some(spec), ..Default::default() };
            assert_eq!(crate::dsp::long_filter(&DspSettings { dsd_out: Some(DSD64_7), ..filtered.clone() }, 44_100, 176_400), Some(spec));
            assert_eq!(crate::dsp::long_filter(&filtered, 44_100, 176_400), None);
        }

        /// The blind test's offline render plays PCM, whatever the settings say about DSD.
        #[test]
        fn rendered_offline_it_stays_pcm() {
            let t = tones(44_100, 1000.0, 3000.0, 0.5, 0, 22_050);
            let base = DspSettings { crossfeed: Some(CrossfeedLevel::DEFAULT), ..Default::default() };
            let plain = render_offline(t.clone(), &base).unwrap();
            let asked = render_offline(t, &DspSettings { dsd_out: Some(DSD64_7), ..base }).unwrap();
            assert_eq!(plain.len(), 2 * 22_050);
            assert!(asked == plain, "the same samples with dsd_out set");
            assert!(asked.iter().all(|v| v.abs() <= 1.0), "samples, not words");
        }

        /// The work split between the render thread and its helper (render_helper.rs) makes
        /// exactly the words one thread makes.
        mod split {
            use super::*;
            use crate::dsp::upsample::{FilterKind as UpKind, FilterSpec};

            /// The hand-off state the render thread's code needs, for a stereo stream.
            fn ring_state(source_rate: f64, device_rate: f64) -> RingState {
                RingState {
                    ring: Ring::new(1024),
                    dop_words: true,
                    channels: 2,
                    source_rate,
                    device_rate,
                    scratch: UnsafeCell::new(Vec::new()),
                    refilling: AtomicBool::new(false),
                    played: AtomicU64::new(0),
                    base_frame: AtomicUsize::new(0),
                    boundary: AtomicU64::new(NO_BOUNDARY),
                    flush_gen: AtomicU64::new(0),
                    flush_ack: AtomicU64::new(0),
                    seeking: AtomicBool::new(false),
                    render_done: AtomicBool::new(false),
                    tail_out: AtomicBool::new(false),
                    quit: AtomicBool::new(false),
                    turns: AtomicU64::new(0),
                    peak: AtomicU32::new(0),
                    underruns: AtomicU64::new(0),
                    starved: AtomicBool::new(false),
                    load: AtomicU32::new(0),
                    eq: None,
                    fir: None,
                }
            }

            /// Stereo at 44.1 kHz, a stretch of each: tones, white noise, silence, a full-scale
            /// sine, a square far beyond full scale (clamped), noise again.
            fn programme(secs: f64) -> Vec<f32> {
                let n = (secs * 44_100.0) as usize;
                let part = n / 6;
                let mut x = 0x9E37_79B9_7F4A_7C15u64;
                let mut noise = move || {
                    x ^= x << 13;
                    x ^= x >> 7;
                    x ^= x << 17;
                    (x >> 11) as f64 / (1u64 << 52) as f64 - 1.0
                };
                (0..n)
                    .flat_map(|i| {
                        let t = i as f64 / 44_100.0;
                        let (l, r) = match i / part {
                            0 => (0.5 * (2.0 * PI * 997.0 * t).sin(), 0.3 * (2.0 * PI * 3000.0 * t).sin()),
                            1 => (0.7 * noise(), 0.7 * noise()),
                            2 => (0.0, 0.0),
                            3 => ((2.0 * PI * 100.0 * t).sin(), -(2.0 * PI * 1000.0 * t).sin()),
                            4 => (if ((t * 200.0) as usize).is_multiple_of(2) { 1.4 } else { -1.4 }, 1.4 * (2.0 * PI * 50.0 * t).sin()),
                            _ => (noise(), 0.25 * noise()),
                        };
                        [l as f32, r as f32]
                    })
                    .collect()
            }

            enum Step {
                /// A block of this many source frames, as `render_loop` reads them.
                Block(usize),
                /// A seek to this frame: everything starts over, fading in.
                Seek(usize),
                /// The end: the tail out a call at a time, then the encoder's own.
                End,
            }

            /// What the render thread puts into the ring for `script` over `pcm`, through the
            /// same code `render_loop` runs, split between two threads or not. With `slow`, the
            /// helper sleeps that long before each job.
            fn render(dsp: &DspSettings, pcm: &[f32], script: &[Step], split: bool, slow: Duration) -> (Vec<f32>, bool) {
                let out = dsp.dsd_out.unwrap();
                let wire = out.rate.wire_rate();
                let rs = ring_state(44_100.0, wire as f64);
                let _ftz = crate::fpu::FlushDenormals::on();
                let mut helper = split.then(|| Helper::start_slowed(|| (), slow).unwrap());
                let mut chain = Chains::new(dsp, None, None, 44_100, wire, 2, split);
                let two_chains = matches!(chain, Chains::Two(_));
                let fade_len = (wire as f64 * FADE_SECS) as u32;
                let mut enc = Encode::new(out, 2, split, fade_len, fade_len);
                assert_eq!(enc.encoders.len(), if split { 2 } else { 1 });
                let (mut all, mut block, mut load) = (Vec::new(), Vec::new(), Load::default());
                let mut src = 0;
                for step in script {
                    match *step {
                        Step::Block(n) => {
                            let input = &pcm[2 * src..2 * (src + n)];
                            src += n;
                            let processed = chain.process(input, 0.9, false, helper.as_mut());
                            enc.run(&rs, processed, &mut block, helper.as_mut());
                            all.extend_from_slice(&block);
                        }
                        Step::Seek(to) => {
                            src = to;
                            chain.reset();
                            enc.reset(&rs, to == 0);
                        }
                        Step::End => loop {
                            let done = tail(&mut chain, Some(&mut enc), helper.as_mut(), &rs, &mut load, &mut block);
                            all.extend_from_slice(&block);
                            if done {
                                break;
                            }
                        },
                    }
                }
                (all, two_chains)
            }

            /// Blocks as the render loop makes them: 2048 frames, shorter ones where a track
            /// (or a crossfade's overlap) ends, a single frame; a seek back, more, the end.
            fn script(frames: usize) -> Vec<Step> {
                let mut s = vec![Step::Block(2048), Step::Block(2048), Step::Block(777), Step::Block(1), Step::Block(2048), Step::Block(5)];
                s.push(Step::Seek(frames / 7));
                let mut at = frames / 7;
                while at < frames {
                    let n = 2048.min(frames - at);
                    s.push(Step::Block(n));
                    at += n;
                }
                s.push(Step::End);
                s
            }

            fn check(dsp: &DspSettings, secs: f64, want_two_chains: bool, slow: Duration) {
                let pcm = programme(secs);
                let script = script(pcm.len() / 2);
                let (one, _) = render(dsp, &pcm, &script, false, Duration::ZERO);
                let (two, two_chains) = render(dsp, &pcm, &script, true, slow);
                let out = dsp.dsd_out.unwrap();
                let what = format!("DSD{}/{}, filter {:?}, crossfeed {:?}", out.rate.multiple(), out.order.get(), dsp.upsample_filter, dsp.crossfeed);
                assert_eq!(two_chains, want_two_chains, "{what}: the chain split");
                assert!(one.len() > (secs * out.rate.wire_rate() as f64 * 2.0 * 0.8) as usize, "{what}: {} words", one.len());
                assert_eq!(one.len(), two.len(), "{what}");
                if let Some(i) = one.iter().zip(&two).position(|(a, b)| a != b) {
                    panic!("{what}: word {i} (frame {}, channel {}) differs", i / 2, i % 2);
                }
            }

            fn settings(rate: DsdRate, order: ModOrder, filter: Option<FilterSpec>) -> DspSettings {
                DspSettings { dsd_out: Some(DsdOut { rate, order }), upsample_filter: filter, ..Default::default() }
            }

            /// Every rate and order, the standard upsampling and a long filter (whose tail
            /// comes out over several calls at the end), through seeks, odd blocks and the end.
            #[test]
            fn two_threads_make_the_words_one_does() {
                let long = Some(FilterSpec { kind: UpKind::Linear, taps: 1 << 16 });
                std::thread::scope(|sc| {
                    for rate in DsdRate::ALL {
                        for order in ModOrder::ALL {
                            for filter in [None, long] {
                                // (Shorter at the higher rates: the same blocks, more words.)
                                let secs = [1.2, 0.8, 0.6][rate as usize];
                                sc.spawn(move || check(&settings(rate, order, filter), secs, true, Duration::ZERO));
                            }
                        }
                    }
                });
            }

            /// Crossfeed mixes the channels: the chain stays whole, the encoder still splits.
            #[test]
            fn a_chain_that_mixes_the_channels_stays_whole() {
                let dsp = DspSettings { crossfeed: Some(CrossfeedLevel::DEFAULT), ..settings(DsdRate::Dsd128, ModOrder::Seventh, None) };
                check(&dsp, 0.6, false, Duration::ZERO);
            }

            /// A helper far slower than the render thread: the render thread waits for it,
            /// nothing deadlocks, and the words are the same.
            #[test]
            fn a_slow_helper_is_waited_for() {
                check(&settings(DsdRate::Dsd64, ModOrder::Fifth, None), 0.5, true, Duration::from_millis(3));
            }

            /// Mono has nothing to split; three channels split two and one.
            #[test]
            fn other_channel_counts() {
                let out = DsdOut { rate: DsdRate::Dsd64, order: ModOrder::Seventh };
                assert_eq!(Encode::new(out, 1, true, 0, 0).encoders.len(), 1);
                let dsp = settings(out.rate, out.order, None);
                assert!(matches!(Chains::new(&dsp, None, None, 44_100, 176_400, 1, true), Chains::One(_)));
                let Chains::Two(t) = Chains::new(&dsp, None, None, 44_100, 176_400, 3, true) else { panic!("three channels split") };
                assert_eq!((t.half, t.channels), (2, 3));
                // Three channels through the split chain and encoder against one of each.
                let frames = 20_000;
                let pcm: Vec<f32> = (0..frames * 3).map(|i| (0.4 * ((i / 3) as f64 * (0.01 + 0.013 * (i % 3) as f64)).sin()) as f32).collect();
                let _ftz = crate::fpu::FlushDenormals::on();
                let mut helper = Helper::start(|| ()).ok();
                let run = |split: bool, helper: Option<&mut Helper>| {
                    let mut helper = helper;
                    let mut chain = Chains::new(&dsp, None, None, 44_100, 176_400, 3, split);
                    let mut enc = Encode::new(out, 3, split, 0, 0);
                    let rs = RingState { channels: 3, ..ring_state(44_100.0, 176_400.0) };
                    let (mut all, mut block) = (Vec::new(), Vec::new());
                    for b in pcm.chunks(2048 * 3) {
                        let p = chain.process(b, 1.0, false, helper.as_deref_mut());
                        enc.run(&rs, p, &mut block, helper.as_deref_mut());
                        all.extend_from_slice(&block);
                    }
                    all
                };
                let one = run(false, None);
                assert!(one.len() > 3 * 70_000);
                assert!(run(true, helper.as_mut()) == one, "three channels split");
            }

            /// Two tracks played through, joined gapless, to the end: the words a device gets,
            /// with the helper and without; and with a slow helper.
            #[test]
            fn a_playback_sounds_the_same_split() {
                let played = |split: bool, slow: Duration| {
                    TEST_SPLIT.with(|t| t.set((split, slow)));
                    let a = tones(44_100, 1000.0, 3000.0, 0.5, 0, 44_100 / 2 + 333);
                    let b = tones(44_100, 440.0, 0.0, 0.9, 0, 44_100 / 3);
                    let p = start(a, &opts(DsdOut { rate: DsdRate::Dsd128, order: ModOrder::Seventh }, true));
                    assert!(p.queue_next(b));
                    let all = pull_all(&p, OutFormat::I32 { bits: 32 });
                    TEST_SPLIT.with(|t| t.set((true, Duration::ZERO)));
                    assert_eq!(p.switches(), 1);
                    assert_eq!(p.underruns(), 0);
                    // Up to the end of the music and the coded silence after it (what follows
                    // is the idle pattern, however many callbacks it took to see the end).
                    let mut words: Vec<[u16; 2]> = all.iter().map(|f| [payload(f[0]), payload(f[1])]).collect();
                    while words.last() == Some(&[DOP_IDLE; 2]) {
                        words.pop();
                    }
                    words
                };
                let one = played(false, Duration::ZERO);
                assert!(one.len() > 352_800 * 8 / 10, "{} words", one.len());
                assert!(played(true, Duration::ZERO) == one, "split");
                assert!(played(true, Duration::from_millis(2)) == one, "split, the helper slow");
            }

            /// The render thread's load (its time per second of audio, waits for the helper
            /// included: what `Playback::load` reports) for 44.1 kHz stereo to every DSD rate
            /// and order, one thread against two, 20 s of the varied programme in 2048-frame
            /// blocks; the best of three runs each.
            /// `cargo test --release -p hifi-engine --lib -- --ignored split::split_speed --nocapture`
            #[test]
            #[ignore]
            fn split_speed() {
                let secs = 20.0;
                let pcm = programme(secs);
                let frames = pcm.len() / 2;
                let script: Vec<Step> = (0..frames).step_by(2048).map(|at| Step::Block(2048.min(frames - at))).chain([Step::End]).collect();
                let long = Some(FilterSpec { kind: UpKind::Linear, taps: 1 << 16 });
                println!("{:<8} {:>5} {:<12} {:>10} {:>10} {:>7}", "rate", "order", "filter", "1 thread", "2 threads", "ratio");
                for (filter, fname) in [(None, "standard"), (long, "Linear 2^16")] {
                    for rate in DsdRate::ALL {
                        for order in ModOrder::ALL {
                            let dsp = settings(rate, order, filter);
                            // Designs cached before the clock starts.
                            render(&dsp, &pcm[..2 * 4096], &[Step::Block(4096)], false, Duration::ZERO);
                            let time = |split: bool| {
                                (0..3)
                                    .map(|_| {
                                        let t = Instant::now();
                                        render(&dsp, &pcm, &script, split, Duration::ZERO);
                                        t.elapsed().as_secs_f64() / secs
                                    })
                                    .fold(f64::INFINITY, f64::min)
                            };
                            let (one, two) = (time(false), time(true));
                            println!("DSD{:<5} {:>5} {:<12} {:>10.4} {:>10.4} {:>7.3}", rate.multiple(), order.get(), fname, one, two, two / one);
                        }
                    }
                }
            }

            /// Stopped while the helper is in the middle of a job: the playback goes away
            /// once that job is through, the threads with it.
            #[test]
            fn stopping_mid_block_waits_for_the_helper_only() {
                TEST_SPLIT.with(|t| t.set((true, Duration::from_millis(150))));
                let t = tones(44_100, 1000.0, 3000.0, 0.5, 0, 44_100 * 3);
                let p = start(t, &opts(DsdOut { rate: DsdRate::Dsd64, order: ModOrder::Fifth }, true));
                TEST_SPLIT.with(|t| t.set((true, Duration::ZERO)));
                std::thread::sleep(Duration::from_millis(40));
                let at = Instant::now();
                drop(p);
                // At most the job under way and the block's second one.
                assert!(at.elapsed() < Duration::from_millis(1000), "took {:?}", at.elapsed());
            }
        }
    }

    fn stereo_route() -> Route {
        Route::new(&crate::channels::default_layout(2), &crate::channels::default_layout(2))
    }

    /// Pause, seek and stop fade over 10 ms instead of clicking. A track playing through, and
    /// every sample once a fade is over, is untouched.
    mod fades {
        use super::*;
        use crate::decode::TrackMeta;

        const FS: u32 = 48_000;
        /// 10 ms at 48 kHz.
        const FADE: usize = 480;
        /// The steepest step a 10 ms fade of a 0.5 signal makes between two samples.
        const SMOOTH: f32 = 0.5 * std::f32::consts::PI / 2.0 / FADE as f32 * 1.05;

        /// A steady 0.5 on both channels: a fade shows as its own shape.
        fn steady(frames: usize) -> Arc<Track> {
            Arc::new(Track::from_samples(FS, 2, Some(24), &vec![0.5; frames * 2], TrackMeta::default()))
        }

        /// Every sample distinct: (i + 1) / 2^20.
        fn ramp(frames: usize) -> Arc<Track> {
            let samples: Vec<f32> = (0..frames).flat_map(|i| [value(i), -value(i)]).collect();
            Arc::new(Track::from_samples(FS, 2, Some(24), &samples, TrackMeta::default()))
        }

        fn value(frame: usize) -> f32 {
            (frame + 1) as f32 / 1_048_576.0
        }

        fn playback(track: Arc<Track>, processing: bool, start_frame: usize, fades: bool) -> Playback {
            let plan = Plan { target: FS as f64, start_frame, lossy: None, resampled: false, processing, dop: false, encode: None, route: stereo_route() };
            Playback::new(track, &PlayOptions { fades, ..Default::default() }, &plan, FS as f64).unwrap()
        }

        /// One callback of `frames` stereo F32 frames; returns the left channel.
        fn callback(p: &Playback, frames: usize) -> Vec<f32> {
            let mut data = vec![0u8; frames * 8];
            p.shared().render(&mut [OutBuf { data: &mut data, channels: 2, format: OutFormat::F32 }]);
            data.chunks_exact(8).map(|f| f32::from_le_bytes(f[..4].try_into().unwrap())).collect()
        }

        /// Callbacks of 512 frames from the processed path, each once the ring can serve it
        /// (or has been told to start over), like a device's clock would ask.
        fn pull(p: &Playback, frames: usize) -> Vec<f32> {
            let rs = p.shared().ring.as_ref().unwrap();
            let mut out = Vec::new();
            while out.len() < frames {
                let deadline = Instant::now() + Duration::from_secs(5);
                while rs.ring.available() < 512 * 2 && !rs.render_done.load(Ordering::Acquire) {
                    assert!(Instant::now() < deadline, "the render thread stalled");
                    std::thread::sleep(Duration::from_millis(1));
                }
                out.extend(callback(p, 512));
            }
            out
        }

        fn steepest(x: &[f32]) -> f32 {
            x.windows(2).map(|w| (w[1] - w[0]).abs()).fold(0f32, f32::max)
        }

        /// A steady `level` on both channels.
        fn steady_at(level: f32, frames: usize) -> Arc<Track> {
            Arc::new(Track::from_samples(FS, 2, Some(24), &vec![level; frames * 2], TrackMeta::default()))
        }

        /// A blind comparison's switch on the direct path: the playing track fades out, the
        /// other fades in from the very frame the first stopped at, and from then on its
        /// samples go out as they are.
        #[test]
        fn a_swap_carries_on_with_the_other_track_at_the_same_frame() {
            let (a, b) = (ramp(FS as usize), steady_at(0.25, FS as usize));
            let p = playback(a.clone(), false, 0, true);
            let first = callback(&p, 1_000);
            assert_eq!(first[999], value(999));
            assert!(p.swap(b.clone()));
            let out = callback(&p, 2_000);
            // The ramp fades out over 10 ms…
            assert!(out[FADE - 1] == 0.0 && out[0] > 0.0);
            // …then the other track fades in, and plays untouched.
            assert!(out[FADE] > 0.0 && out[FADE] < 0.01);
            assert!(out[FADE..2 * FADE].windows(2).all(|w| w[1] >= w[0]));
            assert!(out[2 * FADE..].iter().all(|&v| v == 0.25));
            assert!(Arc::ptr_eq(&p.heard(), &b));
            // No frame was skipped or repeated: the position is what was played.
            assert!((p.position_secs() - 3_000.0 / FS as f64).abs() < 1e-9);
            // Back again: the ramp's own samples, from where the other one stopped.
            assert!(p.swap(a.clone()));
            let back = callback(&p, 2_000);
            assert_eq!(back[1_999], value(3_000 + FADE + 1_999 - FADE));
            assert!(Arc::ptr_eq(&p.heard(), &a));
            // While paused there is nothing to fade: the switch is made at once, silently.
            p.set_paused(true);
            callback(&p, 1_000);
            assert!(p.swap(b.clone()));
            assert!(callback(&p, 100).iter().all(|&v| v == 0.0));
            assert!(Arc::ptr_eq(&p.heard(), &b));
            p.set_paused(false);
            let resumed = callback(&p, 1_000);
            assert!(resumed[0] < 0.01 && resumed[999] == 0.25);
        }

        /// Asked twice before the device wants audio, the last one asked for plays; tracks of
        /// another rate or shape are refused. A swap to the track that already plays fades
        /// just like one to another track: a blind test's switch must sound the same whether
        /// or not X is what was playing.
        #[test]
        fn a_swap_is_refused_where_the_device_would_have_to_switch() {
            let (a, b, c) = (steady_at(0.5, FS as usize), steady_at(0.25, FS as usize), steady_at(0.125, FS as usize));
            let p = playback(a.clone(), false, 0, true);
            callback(&p, 1_000);
            assert!(p.swap(b.clone()) && p.swap(c.clone()));
            callback(&p, 2_000);
            assert!(Arc::ptr_eq(&p.heard(), &c));
            assert!(p.swap(c.clone()));
            let same = callback(&p, 2_000);
            assert!(same[FADE - 1] == 0.0 && same[2 * FADE..].iter().all(|&v| v == 0.125), "the same fade as to another track");
            assert!((p.position_secs() - 5_000.0 / FS as f64).abs() < 1e-9);
            let other_rate = Arc::new(Track::from_samples(96_000, 2, Some(24), &vec![0.5; 2_000], TrackMeta::default()));
            let mono = Arc::new(Track::from_samples(FS, 1, Some(24), &vec![0.5; 2_000], TrackMeta::default()));
            assert!(!p.swap(other_rate) && !p.swap(mono));
            assert!(Arc::ptr_eq(&p.heard(), &c));
        }

        /// The same switch through the processing chain: the render thread carries on with
        /// the other track from the frame being heard, behind a fade.
        #[test]
        fn a_swap_on_the_processed_path_keeps_the_position() {
            let (a, b) = (steady_at(0.5, FS as usize * 4), steady_at(0.25, FS as usize * 4));
            let p = playback(a, true, 0, true);
            let first = pull(&p, 4_096);
            assert!(first.iter().all(|&v| v == 0.5));
            let before = p.position_secs();
            assert!(p.swap(b.clone()));
            // (A device asks for a buffer every few milliseconds; these callbacks come as
            // fast as they can, so give the render thread its moment to take the swap up.)
            let rs = p.shared().ring.as_ref().unwrap();
            let deadline = Instant::now() + Duration::from_secs(5);
            while rs.flush_gen.load(Ordering::Acquire) == rs.flush_ack.load(Ordering::Acquire) {
                assert!(Instant::now() < deadline, "the render thread never took the swap up");
                std::thread::sleep(Duration::from_millis(1));
            }
            let out = pull(&p, 8_192);
            let settled = out.iter().rposition(|&v| v != 0.25).map_or(0, |i| i + 1);
            assert!(settled < 4_096, "the other track is heard within a few buffers ({settled})");
            assert!(out[0] > 0.25 && steepest(&out) < SMOOTH, "a step of {}", steepest(&out));
            assert!(out.iter().any(|&v| v == 0.0), "down to silence in between");
            while !Arc::ptr_eq(&p.heard(), &b) {
                assert!(Instant::now() < deadline, "the other track never became the heard one");
                std::thread::sleep(Duration::from_millis(1));
            }
            // The position moved on by what was heard of the music (not by the silence).
            let moved = p.position_secs() - before;
            assert!(moved > 0.05 && moved < 8_192.0 / FS as f64 + 0.01, "{moved}");
        }

        #[test]
        fn pause_fades_out_and_resume_fades_in() {
            let p = playback(steady(FS as usize), false, 0, true);
            let a = callback(&p, 1_000);
            assert!(a.iter().all(|&v| v == 0.5), "a track from its top starts at full level");
            p.set_paused(true);
            let b = callback(&p, 1_000);
            assert!(b[0] > 0.49 && b[FADE - 1] == 0.0);
            assert!(b[..FADE].windows(2).all(|w| w[1] <= w[0]), "falls all the way");
            assert!(b[FADE..].iter().all(|&v| v == 0.0));
            // What faded out was played: the position counts it.
            assert!((p.position_secs() - (1_000 + FADE) as f64 / FS as f64).abs() < 1e-9);
            assert!(callback(&p, 300).iter().all(|&v| v == 0.0));
            p.set_paused(false);
            let c = callback(&p, 1_000);
            assert!(c[0] > 0.0 && c[0] < 0.01);
            assert!(c[..FADE].windows(2).all(|w| w[1] >= w[0]), "rises all the way");
            assert!(c[FADE - 1..].iter().all(|&v| v == 0.5), "then every sample as it is");
            let all: Vec<f32> = a.into_iter().chain(b).chain(c).collect();
            assert!(steepest(&all) < SMOOTH, "a step of {}", steepest(&all));
        }

        #[test]
        fn a_fade_longer_than_the_buffer_carries_over() {
            let p = playback(steady(FS as usize), false, 0, true);
            callback(&p, 64);
            p.set_paused(true);
            let out: Vec<f32> = (0..10).flat_map(|_| callback(&p, 64)).collect();
            assert!(out[0] > 0.49 && out[FADE - 1] == 0.0 && out[FADE..].iter().all(|&v| v == 0.0));
            assert!(steepest(&out) < SMOOTH);
            // Resumed halfway down: back up from where it was, not from silence.
            p.set_paused(false);
            callback(&p, 64);
            p.set_paused(true);
            let down = callback(&p, 32);
            p.set_paused(false);
            let up = callback(&p, 64);
            assert!(down[31] > 0.0 && (up[0] - down[31]).abs() < SMOOTH);
        }

        #[test]
        fn a_seek_fades_out_then_in_and_lands_on_the_exact_samples() {
            let p = playback(ramp(FS as usize), false, 0, true);
            let a = callback(&p, 1_000);
            assert!(a.iter().enumerate().all(|(i, &v)| v == value(i)));
            assert!(p.seek(0.5));
            let b = callback(&p, 2_000);
            // The old place goes on for 10 ms, falling…
            assert!(b[0] > value(1_000) * 0.99 && b[FADE - 1] == 0.0);
            // …the new one comes up over the next 10…
            let at = FS as usize / 2;
            assert!(b[FADE] > 0.0 && b[FADE] < value(at) * 0.01);
            assert!(b[FADE..2 * FADE].windows(2).all(|w| w[1] > w[0]));
            // …and from there on it is the file, bit for bit.
            assert!((2 * FADE - 1..2_000).all(|i| b[i] == value(at + i - FADE)));
            assert!((p.position_secs() - (at + 2_000 - FADE) as f64 / FS as f64).abs() < 1e-9);
        }

        /// A seek left over for a track that has since been replaced is dropped without a
        /// sound: no fade out and back in at the same place.
        #[test]
        fn a_seek_for_another_track_is_not_heard() {
            let p = playback(ramp(FS as usize), false, 0, true);
            callback(&p, 1_000);
            let other = ramp(100);
            let slots = &p.shared().slots;
            slots.seek_track.store(ptr(&other), Ordering::Release);
            slots.seek_req.store(50, Ordering::Release);
            let out = callback(&p, 1_000);
            assert!(out.iter().enumerate().all(|(i, &v)| v == value(1_000 + i)), "plays straight on");
            assert_eq!(slots.seek_req.load(Ordering::Acquire), NO_SEEK, "and the request is gone");
        }

        #[test]
        fn a_track_picked_up_in_the_middle_fades_in() {
            let p = playback(ramp(FS as usize), false, 10_000, true);
            let a = callback(&p, 1_000);
            assert!(a[0] < value(10_000) * 0.01);
            assert!((FADE - 1..1_000).all(|i| a[i] == value(10_000 + i)));
        }

        /// Started paused (the app restoring where it was): silent and still until resumed,
        /// then the track's first samples exactly — on both paths.
        #[test]
        fn a_playback_started_paused_makes_no_sound_and_starts_exact() {
            for processing in [false, true] {
                let plan = Plan { target: FS as f64, start_frame: 0, lossy: None, resampled: false, processing, dop: false, encode: None, route: stereo_route() };
                let p = Playback::new(ramp(FS as usize), &PlayOptions { start_paused: true, ..Default::default() }, &plan, FS as f64).unwrap();
                for _ in 0..3 {
                    assert!(callback(&p, 512).iter().all(|&v| v == 0.0), "paused: silence");
                }
                assert_eq!(p.position_secs(), 0.0);
                p.fade_out(); // nothing sounds: nothing to wait for
                p.set_paused(false);
                let out = if processing { pull(&p, 2_048) } else { callback(&p, 2_048) };
                assert!(out.iter().enumerate().all(|(i, &v)| v == value(i)), "processing {processing}: from the first sample, as it is");
            }
        }

        /// Back to the top of the track (the "previous" button): the old place fades out, the
        /// track then starts with its own first samples, untouched.
        #[test]
        fn a_seek_to_the_top_starts_the_track_exact() {
            let p = playback(ramp(FS as usize), false, 0, true);
            callback(&p, 5_000);
            assert!(p.seek(0.0));
            let out = callback(&p, 2_000);
            assert_eq!(out[FADE - 1], 0.0);
            assert!((FADE..2_000).all(|i| out[i] == value(i - FADE)));
            // Seeking while paused, before anything sounded since: no fade-out of the old place.
            p.set_paused(true);
            callback(&p, 1_000);
            assert!(p.seek(0.5));
            assert!(callback(&p, 1_000).iter().all(|&v| v == 0.0));
            p.set_paused(false);
            let out = callback(&p, 1_000);
            assert!(out[0] < value(FS as usize / 2) * 0.01, "picked up mid-track: fades in");
            assert_eq!(out[999], value(FS as usize / 2 + 999));
        }

        /// The setting takes hold on what plays, without a restart — and switching it in the
        /// middle of things makes no sound of its own.
        #[test]
        fn fades_can_be_switched_while_playing() {
            for processing in [false, true] {
                let p = playback(steady(FS as usize * 4), processing, 0, true);
                let play = |n: usize| if processing { pull(&p, n) } else { callback(&p, n) };
                assert!(play(1_024).iter().all(|&v| v == 0.5));
                // Off: a pause cuts at once, a resume starts at once.
                p.set_fades(false);
                assert!(play(1_024).iter().all(|&v| v == 0.5), "switching off is not heard");
                p.set_paused(true);
                assert!(callback(&p, 512).iter().all(|&v| v == 0.0));
                // On again while paused: still silent (no tail of what was cut), then a fade in.
                p.set_fades(true);
                assert!(callback(&p, 512).iter().all(|&v| v == 0.0), "processing {processing}");
                p.set_paused(false);
                let up = play(1_024);
                assert!(up[0] < 0.01 && up[FADE - 1..].iter().all(|&v| v == 0.5));
                // Off and on again while it plays: not heard either.
                p.set_fades(false);
                assert!(play(1_024).iter().all(|&v| v == 0.5));
                p.set_fades(true);
                assert!(play(1_024).iter().all(|&v| v == 0.5), "switching on is not heard");
                p.set_paused(true);
                let down = callback(&p, 1_024);
                assert!(down[0] > 0.49 && down[FADE - 1] == 0.0);
            }
        }

        #[test]
        fn without_fades_nothing_is_shaped() {
            let p = playback(ramp(FS as usize), false, 10_000, false);
            assert_eq!(callback(&p, 16)[0], value(10_000));
            assert!(p.seek(0.5));
            assert_eq!(callback(&p, 16)[0], value(FS as usize / 2));
            p.set_paused(true);
            assert!(callback(&p, 16).iter().all(|&v| v == 0.0));
            p.fade_out(); // nothing to wait for
        }

        #[test]
        fn the_processed_path_fades_the_same_way() {
            let p = playback(steady(FS as usize * 4), true, 0, true);
            let mut all = pull(&p, 4_096);
            assert!(all.iter().all(|&v| v == 0.5));
            p.set_paused(true);
            let b = callback(&p, 1_024);
            assert!(b[0] > 0.49 && b[FADE - 1] == 0.0 && b[FADE..].iter().all(|&v| v == 0.0));
            let before = p.position_secs();
            assert!((before - (4_096 + FADE) as f64 / FS as f64).abs() < 1e-9);
            all.extend(b);
            p.set_paused(false);
            let c = pull(&p, 1_024);
            assert!(c[0] < 0.01 && c[FADE - 1..].iter().all(|&v| v == 0.5));
            all.extend(c);
            // A seek: the queued sound fades out before it is thrown away, the new place fades in.
            assert!(p.seek(2.0));
            // (The render thread takes the seek up a moment later.)
            let rs = p.shared().ring.as_ref().unwrap();
            while rs.flush_gen.load(Ordering::Acquire) == rs.flush_ack.load(Ordering::Acquire) {
                std::thread::sleep(Duration::from_millis(1));
            }
            let d = pull(&p, 8_192);
            assert!(d[0] > 0.49 && d[FADE - 1] == 0.0);
            assert!(d[d.len() - 512..].iter().all(|&v| v == 0.5));
            all.extend(d);
            assert!(steepest(&all) < SMOOTH, "a step of {}", steepest(&all));
            // The position starts over at the seek: the faded-out tail isn't counted into it.
            let pos = p.position_secs();
            assert!((2.0..2.0 + (8_192 - FADE) as f64 / FS as f64 + 1e-9).contains(&pos), "{pos}");
            assert_eq!(p.underruns(), 0);
        }

        #[test]
        fn fade_out_waits_for_the_device_to_get_the_fade() {
            let p = playback(steady(FS as usize * 4), false, 0, true);
            let stop = AtomicBool::new(false);
            let heard = std::thread::scope(|s| {
                let device = s.spawn(|| {
                    let mut out = Vec::new();
                    while !stop.load(Ordering::Acquire) {
                        out.extend(callback(&p, 256));
                        std::thread::sleep(Duration::from_millis(2));
                    }
                    out
                });
                std::thread::sleep(Duration::from_millis(30));
                let started = Instant::now();
                p.fade_out();
                assert!(started.elapsed() < Duration::from_millis(200));
                stop.store(true, Ordering::Release);
                device.join().unwrap()
            });
            assert!(p.is_paused());
            assert_eq!(*heard.last().unwrap(), 0.0);
            assert!(steepest(&heard) < SMOOTH);
        }
    }

    /// Volume levelling: each track at the gain set on it.
    mod levelling {
        use super::*;
        use crate::decode::TrackMeta;
        use crate::dsp::loudness::{Basis, Level, LevelMode, LevelSettings};

        fn ramp(start: usize, frames: usize) -> Arc<Track> {
            let samples: Vec<f32> = (start..start + frames).flat_map(|i| [value(i), -value(i)]).collect();
            Arc::new(Track::from_samples(48_000, 2, Some(24), &samples, TrackMeta::default()))
        }

        fn value(frame: usize) -> f32 {
            (frame + 1) as f32 / 1_048_576.0
        }

        fn at(gain: f64) -> Option<Level> {
            Some(Level { gain, basis: Basis::Track, limited: false })
        }

        fn levelled() -> PlayOptions {
            let level = LevelSettings { mode: LevelMode::Track, headroom: false };
            PlayOptions { dsp: DspSettings { level, ..Default::default() }, ..Default::default() }
        }

        /// Play `a` then `b` joined, through the processed path; returns the left channel.
        fn play(a: Arc<Track>, b: Arc<Track>, opts: &PlayOptions, frames: usize) -> Vec<f32> {
            let plan = Plan { target: 48_000.0, start_frame: 0, lossy: None, resampled: false, processing: true, dop: false, encode: None, route: stereo_route() };
            let p = Playback::new(a, opts, &plan, 48_000.0).unwrap();
            assert!(p.queue_next(b));
            let rs = p.shared().ring.as_ref().unwrap();
            let mut out = Vec::new();
            while out.len() < frames {
                while rs.ring.available() < 512 * 2 && !rs.render_done.load(Ordering::Acquire) {
                    std::thread::sleep(Duration::from_millis(1));
                }
                let mut data = vec![0u8; 512 * 8];
                p.shared().render(&mut [OutBuf { data: &mut data, channels: 2, format: OutFormat::F32 }]);
                out.extend(data.chunks_exact(8).map(|f| f32::from_le_bytes(f[..4].try_into().unwrap())));
            }
            out
        }

        #[test]
        fn each_track_plays_at_its_own_gain_to_the_sample() {
            // A is longer than the ring, so B is lined up before the render thread gets to its end.
            let (a, b) = (ramp(0, 60_000), ramp(60_000, 20_000));
            a.set_level(at(0.5));
            b.set_level(at(0.25));
            let out = play(a, b, &levelled(), 80_000);
            // (Halving and quartering are exact in floating point.)
            assert!((0..60_000).all(|i| out[i] == value(i) * 0.5), "the first track at its gain");
            assert!((60_000..80_000).all(|i| out[i] == value(i) * 0.25), "the next one at its own, from its first sample");
        }

        #[test]
        fn a_gain_left_on_a_track_does_nothing_with_levelling_off() {
            let (a, b) = (ramp(0, 60_000), ramp(60_000, 20_000));
            a.set_level(at(0.5));
            let out = play(a, b, &PlayOptions::default(), 80_000);
            assert!((0..80_000).all(|i| out[i] == value(i)));
        }

        #[test]
        fn levelling_takes_the_processed_path_and_says_so() {
            let rates = [RateRange::exact(48_000.0)];
            let speakers = crate::channels::default_layout(2);
            let t = ramp(0, 48_000);
            let plain = plan(&t, &PlayOptions::default(), &rates, "DAC", true, &speakers).unwrap();
            assert!(!plain.processing);
            // On, with nothing known about the track yet: it still goes through the chain, so
            // the next one can join at its own gain.
            let opts = levelled();
            let pl = plan(&t, &opts, &rates, "DAC", true, &speakers).unwrap();
            assert!(pl.processing);
            t.set_level(at(0.5));
            let physical = StreamFormat { sample_rate: 48_000.0, bits: 24, float: false, channels: 2, non_mixable: true };
            let path = signal_path(&t, &opts, &pl, 48_000.0, Some(physical), OutFormat::I24Packed, true, Transport::Usb);
            assert!(!path.bit_perfect);
            assert_eq!(path.level, at(0.5));
            // The track after it shows its own.
            let next = ramp(0, 100);
            next.set_level(at(0.25));
            assert_eq!(path.for_next(&next).level, at(0.25));
            // With levelling off the path is bit-perfect and shows no gain, whatever the track carries.
            let clean = signal_path(&t, &PlayOptions::default(), &plain, 48_000.0, Some(physical), OutFormat::I24Packed, true, Transport::Usb);
            assert!(clean.bit_perfect && clean.level.is_none());
            assert_eq!(clean.level_of(&t), None);
            // The readout follows a level that changes after the start.
            t.set_level(at(0.25));
            assert_eq!(path.level_of(&t), at(0.25));
        }

        /// Pull `frames` stereo frames from the callback, 512 at a time, as a device would;
        /// returns the left channel.
        fn pull(p: &Playback, frames: usize) -> Vec<f32> {
            let rs = p.shared().ring.as_ref().unwrap();
            let mut out = Vec::new();
            let mut data = vec![0u8; 512 * 8];
            while out.len() < frames {
                while rs.ring.available() < 512 * 2 && !rs.render_done.load(Ordering::Acquire) {
                    std::thread::sleep(Duration::from_millis(1));
                }
                p.shared().render(&mut [OutBuf { data: &mut data, channels: 2, format: OutFormat::F32 }]);
                out.extend(data.chunks_exact(8).map(|f| f32::from_le_bytes(f[..4].try_into().unwrap())));
            }
            out
        }

        fn largest_step(x: &[f32]) -> f32 {
            x.windows(2).map(|w| (w[1] - w[0]).abs()).fold(0.0, f32::max)
        }

        /// A track measured as it decodes, its gain following what the meter finds (peak
        /// headroom), played while the decoder is still at it: a quiet second, then one that
        /// peaks over full scale. Nothing goes out over the ceiling, and the gain never steps.
        #[test]
        fn a_track_measured_as_it_plays_never_overshoots_and_never_steps() {
            use crate::dsp::loudness::{CEILING, Follow, Known};
            let rate = 48_000usize;
            // 50 Hz, whole periods: the level jumps at a zero crossing, so the source itself
            // has no step there.
            let wave = |i: usize, amp: f64| (amp * (2.0 * std::f64::consts::PI * i as f64 / 960.0).sin()) as f32;
            let frames = 2 * rate;
            let src: Vec<f32> = (0..frames).flat_map(|i| [wave(i, if i < rate { 0.3 } else { 1.2 }); 2]).collect();
            let t = Arc::new(Track::new(rate as u32, 2, Some(24), false, TrackMeta::default(), frames));
            assert!(t.measure());
            let settings = LevelSettings { mode: LevelMode::Off, headroom: true };
            t.follow(Follow { settings, processing: true, known: Known::default() });
            let opts = PlayOptions { dsp: DspSettings { level: settings, ..Default::default() }, ..Default::default() };
            let plan = Plan { target: 48_000.0, start_frame: 0, lossy: None, resampled: false, processing: true, dop: false, encode: None, route: stereo_route() };
            let p = Playback::new(t.clone(), &opts, &plan, 48_000.0).unwrap();
            // The decoder: 10 ms of audio at a time, the render thread waiting on it.
            let decoder = {
                let (t, src) = (t.clone(), src.clone());
                std::thread::spawn(move || {
                    for piece in src.chunks(2 * 480) {
                        t.push(piece);
                        std::thread::sleep(Duration::from_millis(1));
                    }
                    t.finish(None);
                })
            };
            let out = pull(&p, frames);
            decoder.join().unwrap();
            let peak = out.iter().fold(0f32, |m, v| m.max(v.abs()));
            assert!(peak <= CEILING as f32 + 1e-6, "over the ceiling: {peak}");
            // The loud second plays at the ceiling once the gain is down.
            assert!((peak - CEILING as f32).abs() < 1e-3, "{peak}");
            // A 50 Hz sine at the ceiling moves 0.0063 a sample at most.
            let step = largest_step(&out[..frames]);
            assert!(step < 0.0065, "a jump of {step}");
            assert_eq!(p.underruns(), 0);
        }

        /// A gain that falls is there within one block (the audio it falls for is about to
        /// play); one that rises comes up at LEVEL_RISE_DB_PER_SEC.
        #[test]
        fn a_gain_falls_within_a_block_and_rises_gently() {
            let rate = 48_000usize;
            let t = Arc::new(Track::from_samples(rate as u32, 2, Some(24), &vec![0.5; 6 * rate * 2], TrackMeta::default()));
            t.set_level(at(1.0));
            let plan = Plan { target: 48_000.0, start_frame: 0, lossy: None, resampled: false, processing: true, dop: false, encode: None, route: stereo_route() };
            let p = Playback::new(t.clone(), &levelled(), &plan, 48_000.0).unwrap();
            let mut out = pull(&p, rate / 2);
            t.set_level(at(0.5));
            out.extend(pull(&p, rate * 3 / 2));
            t.set_level(at(1.0));
            out.extend(pull(&p, rate * 4));
            let out = &out[..6 * rate];
            assert!(out.iter().all(|&v| (0.25..=0.5).contains(&v)));
            assert!(largest_step(out) < 1e-3, "a step of {}", largest_step(out));
            let from = |at: usize, what: &dyn Fn(f32) -> bool| at + out[at..].iter().position(|&v| what(v)).unwrap();
            let fall = from(0, &|v| v < 0.5);
            let fallen = from(fall, &|v| v == 0.25);
            assert!(fallen - fall < 2048, "fell over {} frames", fallen - fall);
            let rise = from(fallen, &|v| v > 0.25);
            let risen = from(rise, &|v| v == 0.5);
            // 6.02 dB at 6 dB/s, a block at a time.
            assert!((47_000..=49_200).contains(&(risen - rise)), "rose over {} frames", risen - rise);
            assert!(out[risen..].iter().all(|&v| v == 0.5));
        }

        /// A steady gain takes the path it always did: the chain applies it, to the bit.
        #[test]
        fn a_steady_gain_plays_exactly_as_before() {
            use crate::dsp::loudness::{Follow, Known};
            let samples: Vec<f32> = (0..48_000usize).flat_map(|i| {
                let v = ((i * 7_919) % 10_007) as f32 / 10_007.0 - 0.5;
                [v, -v]
            }).collect();
            let track = || Arc::new(Track::from_samples(48_000, 2, Some(24), &samples, TrackMeta::default()));
            // A fixed level: each sample times the gain, as the chain has always done it.
            let t = track();
            t.set_level(at(0.7));
            let out = render_offline(t, &levelled().dsp).unwrap();
            let g = 0.7f32 as f64;
            assert!(out.len() >= samples.len());
            assert!(samples.iter().zip(&out).all(|(&s, &o)| o == (s as f64 * g) as f32));
            // Measured (here at once: the track is complete) with a gain that never moves:
            // the samples as they are.
            let t = track();
            assert!(t.measure());
            let settings = LevelSettings { mode: LevelMode::Off, headroom: true };
            t.follow(Follow { settings, processing: true, known: Known::default() });
            assert_eq!(t.level(), None);
            let out = render_offline(t, &DspSettings { level: settings, ..Default::default() }).unwrap();
            assert_eq!(&out[..samples.len()], &samples[..]);
        }

        /// The player's own volume (for a DAC with none) comes last, in the callback, after
        /// the track's gain: the meter and the ceiling never see it. A track gets the same
        /// headroom at any volume, what goes out is the levelled signal times the volume, and
        /// at 100 % it is the levelled signal to the bit.
        #[test]
        fn the_players_volume_comes_after_the_level_and_does_not_move_it() {
            use crate::dsp::loudness::{CEILING, Follow, Known};
            let rate = 48_000usize;
            // A second of 50 Hz that peaks over full scale.
            let src: Vec<f32> = (0..rate).flat_map(|i| [(1.2 * (2.0 * std::f64::consts::PI * i as f64 / 960.0).sin()) as f32; 2]).collect();
            let settings = LevelSettings { mode: LevelMode::Off, headroom: true };
            let opts = PlayOptions { dsp: DspSettings { level: settings, ..Default::default() }, ..Default::default() };
            let run = |volume: Option<f32>| {
                let t = Arc::new(Track::from_samples(rate as u32, 2, Some(24), &src, TrackMeta::default()));
                assert!(t.measure());
                t.follow(Follow { settings, processing: true, known: Known::default() });
                let plan = Plan { target: 48_000.0, start_frame: 0, lossy: None, resampled: false, processing: true, dop: false, encode: None, route: stereo_route() };
                let p = Playback::new(t.clone(), &opts, &plan, 48_000.0).unwrap();
                if let Some(v) = volume {
                    assert!(p.start_at_volume(v));
                }
                let out = pull(&p, rate);
                (out[..rate].to_vec(), t.level(), t.measured())
            };
            let (untouched, level, measured) = run(None);
            let peak = untouched.iter().fold(0f32, |m, v| m.max(v.abs()));
            assert!((peak - CEILING as f32).abs() < 1e-3, "the level brings the peak to the ceiling: {peak}");
            assert!(level.is_some_and(|l| l.gain < 1.0));

            let (full, level_full, _) = run(Some(1.0));
            assert_eq!(level_full, level);
            assert_eq!(full, untouched, "at 100 % nothing more is multiplied");

            let (half, level_half, measured_half) = run(Some(0.5));
            assert_eq!(level_half, level, "the same headroom at half volume");
            assert_eq!(measured_half, measured, "the meter saw the same track");
            // (Halving is exact in floating point.)
            assert!(untouched.iter().zip(&half).all(|(&u, &h)| h == u * 0.5), "the levelled signal, times the volume");
        }
    }

    /// Multichannel: 5.1 straight onto a 5.1 device, folded onto a stereo one.
    mod multichannel {
        use super::*;
        use crate::channels::default_layout;
        use crate::decode::TrackMeta;

        /// 5.1 where each channel carries its own constant: FL 0.1, FR 0.2, C 0.3, LFE 0.4, BL 0.5, BR 0.6.
        fn five_one(frames: usize) -> Arc<Track> {
            let samples: Vec<f32> = (0..frames).flat_map(|_| [0.1f32, 0.2, 0.3, 0.4, 0.5, 0.6]).collect();
            Arc::new(Track::from_samples(48_000, 6, Some(24), &samples, TrackMeta::default()))
        }

        fn run(device: &[Speaker], processing: bool) -> Vec<f32> {
            let track = five_one(48_000);
            let opts = PlayOptions::default();
            let mut plan = plan(&track, &opts, &[RateRange::exact(48_000.0)], "test", false, device).unwrap();
            plan.processing = processing;
            let p = Playback::new(track, &opts, &plan, 48_000.0).unwrap();
            let ch = device.len();
            let frames = 256;
            let mut data = vec![0u8; frames * ch * 4];
            if let Some(rs) = p.shared().ring.as_ref() {
                while rs.ring.available() < frames * plan.route.program_channels() {
                    std::thread::sleep(Duration::from_millis(1));
                }
            }
            p.shared().render(&mut [OutBuf { data: &mut data, channels: ch, format: OutFormat::F32 }]);
            // The first frame, every device channel.
            data[..ch * 4].chunks_exact(4).map(|b| f32::from_le_bytes(b.try_into().unwrap())).collect()
        }

        #[test]
        fn five_one_plays_channel_for_channel_on_a_five_one_device() {
            // CoreAudio's 5.1 order: L R Ls Rs C LFE.
            let device = [Speaker::FrontLeft, Speaker::FrontRight, Speaker::SideLeft, Speaker::SideRight, Speaker::FrontCenter, Speaker::Lfe];
            for processing in [false, true] {
                let got = run(&device, processing);
                assert_eq!(got, [0.1, 0.2, 0.5, 0.6, 0.3, 0.4], "processing {processing}");
            }
            let track = five_one(10);
            let opts = PlayOptions::default();
            let p = plan(&track, &opts, &[RateRange::exact(48_000.0)], "test", false, &device).unwrap();
            let path = signal_path(&track, &opts, &p, 48_000.0, None, OutFormat::F32, true, Transport::Usb);
            assert_eq!(path.layout, "5.1");
            assert!(path.downmix.is_none());
        }

        #[test]
        fn five_one_folds_onto_stereo_the_same_either_way() {
            let device = default_layout(2);
            let want_l = (0.1 + 0.3 * std::f32::consts::FRAC_1_SQRT_2 + 0.5 * std::f32::consts::FRAC_1_SQRT_2) / (1.0 + 2.0 * std::f32::consts::FRAC_1_SQRT_2);
            for processing in [false, true] {
                let got = run(&device, processing);
                assert!((got[0] - want_l).abs() < 1e-5, "processing {processing}: {got:?} vs {want_l}");
                assert!(got[1] > got[0], "the right side is louder here");
            }
            let track = five_one(10);
            let opts = PlayOptions::default();
            let p = plan(&track, &opts, &[RateRange::exact(48_000.0)], "test", false, &device).unwrap();
            let path = signal_path(&track, &opts, &p, 48_000.0, None, OutFormat::F32, true, Transport::Usb);
            assert_eq!(path.downmix.as_ref().map(|d| d.to.as_str()), Some("Stereo"));
            assert!(!path.bit_perfect);
        }
    }

    /// A device asking for more than the scratch holds gets all of it, not silence at the end.
    #[test]
    fn a_callback_bigger_than_the_scratch_is_served_whole() {
        let fs = 48_000u32;
        let samples: Vec<f32> = (0..fs as usize * 4).flat_map(|i| [((i % 100) as f32 + 1.0) / 1000.0; 2]).collect();
        let track = Arc::new(Track::from_samples(fs, 2, Some(24), &samples, crate::decode::TrackMeta::default()));
        let opts = PlayOptions { dsp: DspSettings { crossfeed: None, ..Default::default() }, ..Default::default() };
        let plan = Plan { target: fs as f64, start_frame: 0, lossy: None, resampled: false, processing: true, dop: false, encode: None, route: stereo_route() };
        let p = Playback::new(track, &opts, &plan, fs as f64).unwrap();
        let rs = p.shared().ring.as_ref().unwrap();
        // Bigger than the scratch, smaller than the ring (which holds ~0.68 s here).
        let frames = MAX_CALLBACK_FRAMES + 5_000;
        assert!(frames * 2 < rs.ring.capacity());
        while rs.ring.available() < frames * 2 {
            std::thread::sleep(Duration::from_millis(1));
        }
        let mut data = vec![0u8; frames * 2 * 4];
        p.shared().render(&mut [OutBuf { data: &mut data, channels: 2, format: OutFormat::F32 }]);
        let left: Vec<f32> = data.chunks_exact(8).map(|f| f32::from_le_bytes(f[..4].try_into().unwrap())).collect();
        assert!(left.iter().all(|&v| v > 0.0), "silence at {:?}", left.iter().position(|&v| v <= 0.0));
        assert_eq!(rs.played.load(Ordering::Relaxed), frames as u64);
    }

    /// The bit-perfect claim, checked exhaustively: every 24-bit integer survives
    /// decode (i24 / 2^23 → f32) and output (f32 → packed i24) unchanged.
    #[test]
    fn every_24bit_sample_round_trips_exactly() {
        let mut out = [0u8; 3];
        for v in -(1i32 << 23)..(1i32 << 23) {
            OutFormat::I24Packed.write(&mut out, v as f32 / 8_388_608.0);
            let back = i32::from_le_bytes([0, out[0], out[1], out[2]]) >> 8;
            assert_eq!(back, v);
        }
    }

    /// A 16-bit source on a 24-bit DAC is still bit-perfect: same integer, 8 zero bits below.
    #[test]
    fn every_16bit_sample_lands_as_shifted_24bit() {
        let mut out = [0u8; 3];
        for v in i16::MIN..=i16::MAX {
            OutFormat::I24Packed.write(&mut out, v as f32 / 32_768.0);
            let back = i32::from_le_bytes([0, out[0], out[1], out[2]]) >> 8;
            assert_eq!(back, (v as i32) << 8);
        }
    }

    /// DoP words land in every supported container with the marker in the top byte and the
    /// 16 DSD bits right below it, and the markers alternate across callback boundaries.
    #[test]
    fn dop_words_and_markers() {
        let word = 0xFA_1234u32;
        let mut b3 = [0u8; 3];
        OutFormat::I24Packed.write_dop(&mut b3, word);
        assert_eq!(b3, [0x34, 0x12, 0xFA]);
        let mut b4 = [0u8; 4];
        OutFormat::I32 { bits: 32 }.write_dop(&mut b4, word);
        assert_eq!(b4, [0x00, 0x34, 0x12, 0xFA]);
        OutFormat::F32.write_dop(&mut b4, word);
        let i = (f32::from_le_bytes(b4) as f64 * 2f64.powi(31)) as i64 as i32 as u32;
        assert_eq!(i, word << 8, "float path must convert back to the exact word");
        OutFormat::I32 { bits: 24 }.write_dop(&mut b4, 0x05_ABCD);
        assert_eq!(i32::from_le_bytes(b4), 0x05_ABCD);

        // Two callbacks of 3 frames each, stereo I24: markers must run 05 FA 05 | FA 05 FA.
        let phase = AtomicBool::new(false);
        let mut markers = Vec::new();
        for _ in 0..2 {
            let mut data = vec![0u8; 3 * 2 * 3];
            let mut bufs = [OutBuf { data: &mut data, channels: 2, format: OutFormat::I24Packed }];
            fill_dop(&mut bufs, 0..3, 2, &phase, |f, c| (f * 2 + c) as u16);
            for frame in data.chunks(6) {
                assert_eq!(frame[2], frame[5], "both channels share a frame's marker");
                markers.push(frame[2]);
            }
            // Frame 2 is past `avail`: the idle pattern.
            assert_eq!(&data[12..14], &DOP_IDLE.to_le_bytes());
            assert_eq!(&data[0..2], &[0, 0]);
            assert_eq!(&data[3..5], &[1, 0]);
        }
        assert_eq!(markers, [0x05, 0xFA, 0x05, 0xFA, 0x05, 0xFA]);
    }

    /// The software volume (see `Playback::volume`): nothing at all at full level, a glide to
    /// any other level, and never on DoP.
    mod volume {
        use super::*;
        use crate::decode::TrackMeta;
        use crate::dsp::dsd_encode::{DsdRate, ModOrder};

        const FS: u32 = 44_100;
        /// Frames the gain takes from silence to full level at 44.1 kHz: 20 ms.
        const RAMP: usize = 882;

        fn playback(track: Arc<Track>, processing: bool) -> Playback {
            let rate = track.sample_rate as f64;
            let plan = Plan { target: rate, start_frame: 0, lossy: None, resampled: false, processing, dop: track.is_dop(), encode: None, route: stereo_route() };
            Playback::new(track, &PlayOptions::default(), &plan, rate).unwrap()
        }

        /// `frames` integers of `bits` bits: both ends of the range, the values around zero,
        /// then a spread over all of it.
        fn ints(bits: u32, frames: usize) -> Vec<i32> {
            let full = 1i64 << (bits - 1);
            let mut seed = 0x2545_F491_4F6C_DD1Du64;
            let mut v = vec![-full as i32, (full - 1) as i32, 0, 1, -1, 2, -2];
            while v.len() < frames {
                seed = seed.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1_442_695_040_888_963_407);
                v.push(((seed >> 33) as i64 % (2 * full) - full) as i32);
            }
            v
        }

        /// A stereo track of `bits`-bit samples: `ints` on the left, their negatives (the
        /// lowest one aside) on the right.
        fn int_track(bits: u32, ints: &[i32]) -> Arc<Track> {
            let full = (1i64 << (bits - 1)) as f32;
            let samples: Vec<f32> = ints.iter().flat_map(|&v| [v as f32 / full, v.max(-(full as i32) + 1) as f32 / -full]).collect();
            Arc::new(Track::from_samples(FS, 2, Some(bits), &samples, TrackMeta::default()))
        }

        /// A steady 0.5 on both channels: a change of level shows as its own shape.
        fn steady(frames: usize) -> Arc<Track> {
            Arc::new(Track::from_samples(FS, 2, Some(24), &vec![0.5; frames * 2], TrackMeta::default()))
        }

        /// One callback of `frames` stereo frames into a 32-bit container; the left channel's
        /// words as a DAC gets them.
        fn words(p: &Playback, frames: usize) -> Vec<i32> {
            let mut data = vec![0u8; frames * 8];
            p.shared().render(&mut [OutBuf { data: &mut data, channels: 2, format: OutFormat::I32 { bits: 32 } }]);
            data.chunks_exact(8).map(|f| i32::from_le_bytes(f[..4].try_into().unwrap())).collect()
        }

        /// One callback of `frames` stereo F32 frames; returns the left channel.
        fn callback(p: &Playback, frames: usize) -> Vec<f32> {
            let mut data = vec![0u8; frames * 8];
            p.shared().render(&mut [OutBuf { data: &mut data, channels: 2, format: OutFormat::F32 }]);
            data.chunks_exact(8).map(|f| {
                assert_eq!(f[..4], f[4..], "both channels move together");
                f32::from_le_bytes(f[..4].try_into().unwrap())
            }).collect()
        }

        /// `total` frames in callbacks of 97 (so a glide runs over many of them).
        fn pull(p: &Playback, total: usize) -> Vec<f32> {
            let mut out = Vec::new();
            while out.len() < total {
                out.extend(callback(p, 97.min(total - out.len())));
            }
            out
        }

        /// At full level a 16- or 24-bit source reaches a 32-bit DAC as its own integers,
        /// shifted to the top of the word: with the volume never touched, set to 100 %, and
        /// back at 100 % after a spell lower down.
        #[test]
        fn full_level_is_bit_exact_in_a_32_bit_container() {
            for bits in [16u32, 24] {
                let src = ints(bits, 6_000);
                let exact: Vec<i32> = src.iter().map(|&v| v << (32 - bits)).collect();

                let untouched = playback(int_track(bits, &src), false);
                assert_eq!(untouched.volume_db(), None);
                let out: Vec<i32> = (0..6).flat_map(|_| words(&untouched, 1_000)).collect();
                assert_eq!(out, exact, "{bits} bits, the volume never touched");

                let full = playback(int_track(bits, &src), false);
                full.volume().unwrap().set(1.0);
                assert!(full.start_at_volume(1.0));
                let out: Vec<i32> = (0..18).flat_map(|_| words(&full, 333)).collect();
                assert_eq!(out[..], exact[..5_994], "{bits} bits, at 100 %");

                let p = playback(int_track(bits, &src), false);
                let volume = p.volume().unwrap();
                volume.set(0.5);
                assert!((p.volume_db().unwrap() + 6.0206).abs() < 1e-3);
                let low = words(&p, 1_000);
                assert_ne!(low[900..], exact[900..1_000], "{bits} bits: turned down, the samples are scaled");
                volume.set(1.0);
                assert_eq!(p.volume_db(), None);
                // Back up over half the ramp, then nothing is multiplied any more.
                words(&p, 1_000);
                let out: Vec<i32> = (0..4).flat_map(|_| words(&p, 1_000)).collect();
                assert_eq!(out[..], exact[2_000..], "{bits} bits, back at 100 %");
            }
        }

        /// Turned down, the samples are the source's times the gain, rounded to the DAC's word.
        #[test]
        fn below_full_level_the_samples_are_scaled() {
            let src = ints(24, 2_000);
            let p = playback(int_track(24, &src), false);
            assert!(p.start_at_volume(0.25));
            let out = words(&p, 2_000);
            for (i, (&got, &v)) in out.iter().zip(&src).enumerate() {
                // (A 24-bit integer times 2^-2 is exact; the word is it shifted up.)
                assert_eq!(got, v << 6, "frame {i}");
            }
        }

        /// A new level is reached at a steady rate (full scale in 20 ms), from one callback
        /// into the next, without a jump: down, and back up to exactly the source's samples.
        #[test]
        fn a_change_glides() {
            // The biggest move between two frames of a 0.5 signal.
            let smooth = 0.5 / RAMP as f32 * 1.01;
            // 0.75 of full scale, at 1/882 a frame.
            let glide = (0.75 * RAMP as f32).ceil() as usize;
            let p = playback(steady(10_000), false);
            let volume = p.volume().unwrap();
            assert!(callback(&p, 100).iter().all(|&v| v == 0.5));

            volume.set(0.25);
            let down = pull(&p, 2_000);
            assert!(down[0] < 0.5 && down[0] > 0.5 - smooth, "it starts moving at once: {}", down[0]);
            assert!(down.windows(2).all(|w| w[1] <= w[0] && w[0] - w[1] <= smooth), "no jump on the way down");
            assert!(down[glide - 2] > 0.125, "not there before {glide} frames");
            assert!(down[glide..].iter().all(|&v| v == 0.125), "exactly the new level after them");
            let half = down[glide / 2];
            assert!((half - 0.3125).abs() < 0.002, "half way after half the time: {half}");

            volume.set(1.0);
            let up = pull(&p, 2_000);
            assert!(up.windows(2).all(|w| w[1] >= w[0] && w[1] - w[0] <= smooth), "no jump on the way up");
            assert!(up[glide..].iter().all(|&v| v == 0.5), "the source's own samples again");

            // To silence and from it.
            volume.set(0.0);
            let off = pull(&p, 2_000);
            assert!(off.windows(2).all(|w| w[0] - w[1] <= smooth));
            assert!(off[RAMP..].iter().all(|&v| v == 0.0));
            assert_eq!(p.volume_db(), Some(-144.0));
        }

        /// A playback started at a level plays its first frame at it, on both paths: never a
        /// moment louder than the listener left the volume.
        #[test]
        fn a_playback_starts_at_the_level_it_is_given() {
            for processing in [false, true] {
                let p = playback(steady(FS as usize), processing);
                assert!(p.start_at_volume(0.25));
                let out = pull(&p, 4_000);
                assert!(out.iter().all(|&v| v == 0.125), "processing {processing}: {:?}", &out[..4]);
                // The processed path glides the same way.
                p.volume().unwrap().set(0.5);
                let up = pull(&p, 2_000);
                assert!(up.windows(2).all(|w| w[1] >= w[0] && w[1] - w[0] <= 0.5 / RAMP as f32 * 1.01), "processing {processing}");
                assert!(up[RAMP / 4 + 1..].iter().all(|&v| v == 0.25), "processing {processing}");
            }
        }

        /// The level set while paused is the level the music comes back at.
        #[test]
        fn a_level_set_during_a_pause_is_there_at_play() {
            let p = playback(steady(20_000), false);
            p.set_fades(false);
            pull(&p, 500);
            p.set_paused(true);
            pull(&p, 200);
            p.volume().unwrap().set(0.5);
            assert!(pull(&p, 2_000).iter().all(|&v| v == 0.0));
            p.set_paused(false);
            assert!(pull(&p, 1_000).iter().all(|&v| v == 0.25));
        }

        /// DoP has no software volume, and its words go out as they are: a DSD track's own
        /// bits, and PCM encoded to DSD.
        #[test]
        fn dop_has_none_and_is_never_touched() {
            let dsd = || {
                let t = Track::new_dop(2_822_400, 2, TrackMeta::default(), 4_000);
                t.push_dop(&(0..16_000u32).map(|i| (i * 37 % 251) as u8).collect::<Vec<_>>());
                t.finish(None);
                Arc::new(t)
            };
            let render = |p: &Playback| {
                let mut data = vec![0u8; 5_000 * 2 * 3];
                for piece in data.chunks_mut(997 * 6) {
                    p.shared().render(&mut [OutBuf { data: piece, channels: 2, format: OutFormat::I24Packed }]);
                }
                data
            };
            let plain = render(&playback(dsd(), false));
            let p = playback(dsd(), false);
            assert!(p.volume().is_none());
            assert!(!p.start_at_volume(0.25));
            assert_eq!(p.volume_db(), None);
            // Even with a gain forced in behind the API's back, the words are the track's.
            p.shared().volume.store(0.25f32.to_bits(), Ordering::Relaxed);
            p.shared().volume_now.store(0.25f32.to_bits(), Ordering::Relaxed);
            assert_eq!(render(&p), plain);

            let out = DsdOut { rate: DsdRate::Dsd64, order: ModOrder::Fifth };
            let opts = PlayOptions { dsp: DspSettings { dsd_out: Some(out), ..Default::default() }, ..Default::default() };
            let pcm = Arc::new(Track::from_samples(FS, 2, Some(24), &vec![0.25; 8_820], TrackMeta::default()));
            let rates = [44_100.0, 176_400.0].map(RateRange::exact);
            let plan = plan(&pcm, &opts, &rates, "DAC", true, &crate::channels::default_layout(2)).unwrap();
            assert_eq!(plan.encode, Some(out));
            let encoded = Playback::new(pcm, &opts, &plan, 176_400.0).unwrap();
            assert!(encoded.volume().is_none());
            assert!(!encoded.start_at_volume(0.25));
        }
    }

    /// Bit-perfect and "cut to 24" go by the bits a source's samples carry, not its width.
    mod source_bits {
        use super::*;

        fn track(bits: u32, float: bool) -> Track {
            let mut t = Track::from_samples(48_000, 2, Some(bits), &[0.25; 9_600], Default::default());
            t.float = float;
            t
        }

        /// The path of a plain playback on a 24-bit DAC.
        fn on_24_bits(t: &Track) -> SignalPath {
            let plan = plan(t, &PlayOptions::default(), &[RateRange::exact(48_000.0)], "DAC", true, &crate::channels::default_layout(2)).unwrap();
            let physical = StreamFormat { sample_rate: 48_000.0, bits: 24, float: false, channels: 2, non_mixable: true };
            signal_path(t, &PlayOptions::default(), &plan, 48_000.0, Some(physical), OutFormat::I24Packed, true, Transport::Usb)
        }

        /// The path of a plain playback on a DAC of this format, written as `out`.
        fn on(t: &Track, physical_bits: u32, physical_float: bool, out: OutFormat) -> SignalPath {
            let plan = plan(t, &PlayOptions::default(), &[RateRange::exact(48_000.0)], "DAC", true, &crate::channels::default_layout(2)).unwrap();
            let physical = StreamFormat { sample_rate: 48_000.0, bits: physical_bits, float: physical_float, channels: 2, non_mixable: true };
            signal_path(t, &PlayOptions::default(), &plan, 48_000.0, Some(physical), out, true, Transport::Usb)
        }

        /// 32-bit float on the 24-bit grid (24-bit integers stored as float).
        fn on_grid() -> Track {
            let t = track(32, true);
            let music: Vec<f32> = (1..=crate::decode::PADDED_AFTER as i32).map(|i| (i * 1999 - 4_000_000) as f32 / 8_388_608.0).collect();
            t.note_f32([&music[..]]);
            t
        }

        /// 32-bit float finer than 24 bits, on the 32-bit grid.
        fn on_32_grid() -> Track {
            let t = track(32, true);
            t.note_f32([&vec![2f32.powi(-25); crate::decode::PADDED_AFTER][..]]);
            t
        }

        /// 32-bit float finer than 32 bits.
        fn off_grid() -> Track {
            let t = track(32, true);
            t.note_f32([&vec![2f32.powi(-25); crate::decode::PADDED_AFTER][..], &[2f32.powi(-40)][..]]);
            t
        }

        #[test]
        fn a_float_file_on_the_24_bit_grid_is_not_cut() {
            let t = on_grid();
            for out in [OutFormat::I24Packed, OutFormat::I32 { bits: 32 }, OutFormat::I32 { bits: 24 }] {
                let p = on(&t, if out == OutFormat::I24Packed { 24 } else { 32 }, false, out);
                assert_eq!((p.source_bits, p.bit_perfect, p.source_truncated), (Some(32), true, false), "{out:?}");
            }
            let p = on(&t, 32, true, OutFormat::F32);
            assert_eq!((p.bit_perfect, p.source_truncated), (true, false));
            // Not to 16 bits.
            let p = on(&t, 16, false, OutFormat::I16);
            assert_eq!((p.bit_perfect, p.source_truncated), (false, false));
            // 64-bit float is more than f32 holds.
            let p = on_24_bits(&track(64, true));
            assert_eq!((p.bit_perfect, p.source_truncated), (false, true));
            let p = on(&track(64, true), 32, true, OutFormat::F32);
            assert_eq!((p.bit_perfect, p.source_truncated), (false, true));
        }

        /// A float sample like 2^-25 is exact in f32, rounds to 0 in 24 bits and is a whole
        /// number in 32: whole on a true 32-bit integer path or a float one, cut on anything
        /// narrower.
        #[test]
        fn a_float_file_on_the_32_bit_grid_is_whole_in_32_bits() {
            let t = on_32_grid();
            assert_eq!(t.significant_bits(), Some(32));
            let whole = [
                (32, true, OutFormat::F32),
                (32, false, OutFormat::I32 { bits: 32 }),
                // Float written, the OS turning it into the DAC's 32-bit integers exactly.
                (32, false, OutFormat::F32),
            ];
            for (bits, float, out) in whole {
                let p = on(&t, bits, float, out);
                assert_eq!((p.source_bits, p.bit_perfect, p.source_truncated), (Some(32), true, false), "{bits} {float} {out:?}");
            }
            let cut = [
                (24, false, OutFormat::I24Packed),
                (32, false, OutFormat::I32 { bits: 24 }),
                // A 24-bit DAC behind a 32-bit container.
                (24, false, OutFormat::I32 { bits: 32 }),
                (24, false, OutFormat::F32),
                (16, false, OutFormat::I16),
            ];
            for (bits, float, out) in cut {
                let p = on(&t, bits, float, out);
                assert_eq!((p.bit_perfect, p.source_truncated), (false, true), "{bits} {float} {out:?}");
            }
        }

        /// What a cut source is cut to, and whether it is float (rounded, not shorn): a float
        /// file on a 32-bit integer DAC is rounded to 32 bits, not cut to 24.
        #[test]
        fn a_cut_source_says_what_it_is_cut_to() {
            let cut = |p: &SignalPath| (p.source_truncated, p.source_float, p.source_kept_bits);
            assert_eq!(cut(&on(&off_grid(), 32, false, OutFormat::I32 { bits: 32 })), (true, true, Some(32)));
            assert_eq!(cut(&on(&off_grid(), 24, false, OutFormat::I32 { bits: 32 })), (true, true, Some(24)));
            assert_eq!(cut(&on(&on_32_grid(), 16, false, OutFormat::I16)), (true, true, Some(16)));
            // Float all the way narrows nothing.
            assert_eq!(cut(&on(&off_grid(), 32, true, OutFormat::F32)), (false, true, None));
            // A 32-bit integer source goes through our f32 samples: 24 bits, whatever the DAC.
            let t = track(32, false);
            t.note_int32([&vec![1i32; crate::decode::PADDED_AFTER][..]]);
            assert_eq!(cut(&on(&t, 32, false, OutFormat::I32 { bits: 32 })), (true, false, Some(24)));
            // 64-bit float: f32's 24 bits.
            assert_eq!(cut(&on_24_bits(&track(64, true))), (true, true, Some(24)));
        }

        /// A float sample like 2^-40 is exact in f32 and no 32-bit integer: whole only while it
        /// stays float all the way.
        #[test]
        fn a_float_file_finer_than_32_bits_is_whole_only_as_float() {
            let t = off_grid();
            assert_eq!(t.significant_bits(), Some(crate::decode::BEYOND_32_BITS));
            let p = on(&t, 32, true, OutFormat::F32);
            assert_eq!((p.source_bits, p.bit_perfect, p.source_truncated), (Some(32), true, false));
            for (bits, out) in [(24, OutFormat::I24Packed), (32, OutFormat::I32 { bits: 32 }), (16, OutFormat::I16)] {
                let p = on(&t, bits, false, out);
                assert_eq!((p.bit_perfect, p.source_truncated), (false, true), "{out:?}");
            }
            // Float written, the OS rounding it to the DAC's integers.
            for bits in [24, 32] {
                let p = on(&t, bits, false, OutFormat::F32);
                assert_eq!((p.bit_perfect, p.source_truncated), (false, true), "{bits}");
            }
        }

        /// A 32-bit integer source with real low bits stays cut on a 32-bit integer path: our
        /// f32 samples hold 24 of its bits, unlike a float source's.
        #[test]
        fn a_32_bit_integer_file_is_cut_on_a_32_bit_path_too() {
            let full = track(32, false);
            full.note_int32([&[0x1234_5678, -0x0765_4321][..]]);
            for (float, out) in [(false, OutFormat::I32 { bits: 32 }), (true, OutFormat::F32)] {
                let p = on(&full, 32, float, out);
                assert_eq!((p.bit_perfect, p.source_truncated), (false, true), "{out:?}");
            }
        }

        /// A float file that starts with silence: nothing decided, not on the grid, until the
        /// music shows it is.
        #[test]
        fn a_float_file_settles_after_its_silence() {
            let t = track(32, true);
            t.note_f32([&[0.0; 20_000][..]]);
            let p = on_24_bits(&t);
            assert_eq!((p.bit_perfect, p.source_truncated), (false, true));
            let music: Vec<f32> = (1..=crate::decode::PADDED_AFTER as i32).map(|i| i as f32 / 8_388_608.0).collect();
            t.note_f32([&music[..]]);
            assert_eq!(p.now(&t), (true, false));
            let next = p.for_next(&t);
            assert_eq!((next.bit_perfect, next.source_truncated), (true, false));
            // An off-grid float following on an integer path: cut; on a float path: whole.
            assert_eq!(p.now(&off_grid()), (false, true));
            assert_eq!(p.now(&on_32_grid()), (false, true));
            let float_path = on(&t, 32, true, OutFormat::F32);
            assert_eq!(float_path.now(&off_grid()), (true, false));
            // On a 32-bit integer path: whole on the 32-bit grid, cut off it.
            let int32_path = on(&t, 32, false, OutFormat::I32 { bits: 32 });
            assert_eq!(int32_path.now(&on_32_grid()), (true, false));
            assert_eq!(int32_path.now(&off_grid()), (false, true));
        }

        #[test]
        fn a_32_bit_integer_file_is_cut_unless_padded() {
            let full = track(32, false);
            full.note_int32([&[0x1234_5678, -0x0765_4321][..]]);
            let p = on_24_bits(&full);
            assert_eq!((p.source_bits, p.bit_perfect, p.source_truncated), (Some(32), false, true));
            let padded = track(32, false);
            padded.note_int32([&vec![0x0012_3400; crate::decode::PADDED_AFTER][..]]);
            let p = on_24_bits(&padded);
            assert_eq!((p.source_bits, p.bit_perfect, p.source_truncated), (Some(32), true, false));
        }

        #[test]
        fn narrower_files_are_as_before() {
            for bits in [16, 24] {
                let p = on_24_bits(&track(bits, false));
                assert_eq!((p.source_bits, p.bit_perfect, p.source_truncated), (Some(bits), true, false));
            }
        }

        /// The path is made at the start, while the file's first samples may still be silence:
        /// it says cut, and `now` follows once the music shows the padding.
        #[test]
        fn a_padded_file_settles_after_the_start() {
            let t = track(32, false);
            t.note_int32([&[0; 20_000][..]]);
            let p = on_24_bits(&t);
            assert_eq!((p.bit_perfect, p.source_truncated), (false, true));
            t.note_int32([&vec![0x0012_3400; crate::decode::PADDED_AFTER][..]]);
            assert_eq!(p.now(&t), (true, false));
            let next = p.for_next(&t);
            assert_eq!((next.bit_perfect, next.source_truncated), (true, false));
            // A path that processes stays processed.
            let pl = Plan { target: 48_000.0, start_frame: 0, lossy: None, resampled: false, processing: true, dop: false, encode: None, route: stereo_route() };
            let physical = StreamFormat { sample_rate: 48_000.0, bits: 24, float: false, channels: 2, non_mixable: true };
            let processed = signal_path(&t, &PlayOptions::default(), &pl, 48_000.0, Some(physical), OutFormat::I24Packed, true, Transport::Usb);
            assert_eq!(processed.now(&t), (false, false));
        }
    }

    #[test]
    fn full_scale_clamps_instead_of_wrapping() {
        let mut out = [0u8; 2];
        OutFormat::I16.write(&mut out, 1.0);
        assert_eq!(i16::from_le_bytes(out), i16::MAX);
        OutFormat::I16.write(&mut out, -1.0);
        assert_eq!(i16::from_le_bytes(out), i16::MIN);
    }

    /// Pins today's bytes on the direct path, PCM and DoP, before native DSD is added beside
    /// them: whole playbacks (lead-in, music, a pause, a seek, a gapless join, the end and the
    /// silence after it) in every format a device takes, digested. A change here means the
    /// wire changed for listeners who never chose native DSD.
    /// Native DSD: the same frames as DoP, straight into the wire's layout.
    mod native_out {
        use super::*;
        use crate::usb_audio::dsd::{BitOrder, DsdLayout, NativePacker};

        /// A native playback and its DoP twin, fed the same frames: each channel's DSD bytes,
        /// oldest first, as each side sent them.
        struct Twins {
            dop: Playback,
            native: Playback,
            packer: NativePacker,
            from_dop: [Vec<u8>; 2],
            from_native: [Vec<u8>; 2],
            /// Carried bytes dropped in front of a jump.
            dropped: usize,
        }

        impl Twins {
            fn new(dop: Playback, native: Playback, layout: DsdLayout) -> Self {
                native.shared().mark_native();
                Self { dop, native, packer: NativePacker::new(layout, 2), from_dop: Default::default(), from_native: Default::default(), dropped: 0 }
            }

            fn both(&self, f: impl Fn(&Playback)) {
                f(&self.dop);
                f(&self.native);
            }

            /// One transfer of `wire_frames` stereo frames on the native side, and a DoP
            /// callback of as many payload frames as it holds.
            fn call(&mut self, wire_frames: usize) {
                let layout = self.packer.layout();
                let b = layout.subslot_bytes();
                let mut data = vec![layout.idle(); wire_frames * 2 * b];
                // In front of a jump the packer drops the byte it carried: DoP had sent it.
                let jump = self.native.shared().jump_pending();
                if jump && self.packer.carrying() {
                    for c in 0..2 {
                        self.from_dop[c].pop();
                    }
                    self.dropped += 1;
                }
                // What the packer will hold this time, asked of a copy.
                let mut copy = self.packer.clone();
                if jump {
                    copy.reset();
                }
                let payloads = copy.begin(&mut data.clone());
                self.native.shared().render_native(&mut data, &mut self.packer);
                for c in 0..2 {
                    for k in 0..wire_frames * b {
                        let byte = data[layout.offset(k, c, 2)];
                        self.from_native[c].push(if layout.bits == BitOrder::OldestLsb { byte.reverse_bits() } else { byte });
                    }
                }
                let format = OutFormat::I32 { bits: 32 };
                let mut dop = vec![0u8; payloads * 2 * 4];
                self.dop.shared().render(&mut [OutBuf { data: &mut dop, channels: 2, format }]);
                for f in dop.chunks_exact(8) {
                    for c in 0..2 {
                        let w = super::dsd_out::word(&f[c * 4..c * 4 + 4], format);
                        self.from_dop[c].extend(super::dsd_out::payload(w).to_be_bytes());
                    }
                }
            }

            /// Every DSD byte the native side sent is the one DoP sent (DoP may be a byte
            /// ahead: one the packer carries over to its next transfer).
            fn agree(&self, what: &str) {
                for c in 0..2 {
                    let (n, d) = (&self.from_native[c], &self.from_dop[c]);
                    assert!(d.len() >= n.len() && d.len() - n.len() <= 1, "{what}: {} vs {} bytes", n.len(), d.len());
                    if let Some(i) = n.iter().zip(d).position(|(a, b)| a != b) {
                        panic!("{what}, channel {c}: byte {i} is {:#04x}, DoP has {:#04x}", n[i], d[i]);
                    }
                }
            }
        }

        /// A DSD track, joined gapless to the next, through a pause, a seek and the end: the
        /// native wire carries exactly DoP's payloads, in every layout, in transfers of odd
        /// sizes (one-byte words carry a byte over).
        #[test]
        fn the_same_dsd_as_dop_in_every_layout() {
            use super::wire_pins::{dop_track, playback};
            let (a, b) = (dop_track(6_001, 0x1234_5678), dop_track(2_500, 0x9abc_def1));
            for layout in DsdLayout::ALL {
                let twin = || {
                    let p = playback(&a, true);
                    assert!(p.queue_next(b.clone()));
                    p
                };
                let mut t = Twins::new(twin(), twin(), layout);
                for _ in 0..3 {
                    t.call(173);
                }
                t.both(|p| p.set_paused(true));
                t.call(211);
                t.both(|p| p.set_paused(false));
                t.call(97);
                t.both(|p| assert!(p.seek(0.004)));
                let mut n = 0;
                while !t.native.is_finished() {
                    t.call(331);
                    n += 1;
                    assert!(n < 1_000, "never finished");
                }
                t.call(64);
                assert!(t.dop.is_finished());
                assert_eq!((t.native.switches(), t.native.position_secs()), (t.dop.switches(), t.dop.position_secs()), "{}", layout.name());
                t.agree(&layout.name());
                assert_eq!(t.dropped, usize::from(layout.subslot_bytes() == 1), "a byte carried to the seek: {}", layout.name());
                // Music and silence both went out.
                assert!(t.from_native[0].iter().any(|&b| b != 0x69) && t.from_native[0].ends_with(&[0x69; 64]));
            }
        }

        /// A track that ends inside a transfer's last payload (one-byte words): not finished
        /// until the next transfer has sent the byte the packer kept, so a stream stopped on
        /// `is_finished` loses none of the music.
        #[test]
        fn the_last_byte_goes_out_before_the_end() {
            use super::wire_pins::{dop_track, playback};
            const N: usize = 1_000;
            for layout in [DsdLayout::U8, DsdLayout::U8_REV] {
                let a = dop_track(N, 0x5eed_0001);
                let mut t = Twins::new(playback(&a, false), playback(&a, false), layout);
                t.call(2 * N - 1);
                assert!(t.dop.is_finished(), "DoP is done");
                assert!(!t.native.is_finished(), "{}: a byte is still to go", layout.name());
                t.call(1);
                assert!(t.native.is_finished(), "{}", layout.name());
                for c in 0..2 {
                    assert_eq!(t.from_native[c], t.from_dop[c], "{}, channel {c}", layout.name());
                }
                // Idle carried over after the end is not music: finished it stays.
                t.call(3);
                assert!(t.native.is_finished(), "{}", layout.name());

                // A transfer that ends inside the first idle payload past the music: finished.
                let mut t = Twins::new(playback(&a, false), playback(&a, false), layout);
                t.call(2 * N + 1);
                assert!(t.native.is_finished(), "{}: only idle is carried", layout.name());
            }
        }

        /// PCM encoded to DSD: the render thread's words reach the native wire as they reach
        /// DoP.
        #[test]
        fn encoded_pcm_goes_native_too() {
            use super::dsd_out::{DSD64_7, opts, start, tones, wait};
            for layout in [DsdLayout::U32_BE, DsdLayout::U8_REV] {
                let track = || tones(44_100, 1000.0, 3000.0, 0.5, 0, 44_100 / 2);
                let o = opts(DSD64_7, true);
                let mut t = Twins::new(start(track(), &o), start(track(), &o), layout);
                let mut n = 0;
                while !t.native.is_finished() || !t.dop.is_finished() {
                    t.both(wait);
                    t.call(257);
                    n += 1;
                    assert!(n < 10_000, "never finished");
                }
                t.agree(&layout.name());
                assert!(t.from_native[0].len() > 44_100 * 64 / 8 / 2);
            }
        }
    }

    pub(crate) mod wire_pins {
        use super::*;
        use crate::decode::TrackMeta;

        fn fnv(h: &mut u64, bytes: &[u8]) {
            for &b in bytes {
                *h ^= u64::from(b);
                *h = h.wrapping_mul(0x0100_0000_01b3);
            }
        }

        /// A finished DoP track at DSD64 of `frames` frames of pseudo-random payload.
        pub(crate) fn dop_track(frames: usize, seed: u32) -> Arc<Track> {
            let t = Track::new_dop(2_822_400, 2, TrackMeta::default(), frames);
            let mut x = seed;
            let bytes: Vec<u8> = (0..frames * 4)
                .map(|_| {
                    x ^= x << 13;
                    x ^= x >> 17;
                    x ^= x << 5;
                    x as u8
                })
                .collect();
            t.push_dop(&bytes);
            t.finish(None);
            Arc::new(t)
        }

        /// A finished 24-bit stereo PCM track, every sample distinct.
        fn pcm_track(frames: usize, from: usize) -> Arc<Track> {
            let samples: Vec<f32> = (from..from + frames)
                .flat_map(|i| {
                    let v = ((i * 7_919) % 8_388_608) as f32 / 8_388_608.0 - 0.5;
                    [v, -v * 0.5]
                })
                .collect();
            Arc::new(Track::from_samples(44_100, 2, Some(24), &samples, TrackMeta::default()))
        }

        pub(crate) fn playback(first: &Arc<Track>, fades: bool) -> Playback {
            let plan = Plan { target: first.sample_rate as f64, start_frame: 0, lossy: None, resampled: false, processing: false, dop: first.is_dop(), encode: None, route: stereo_route() };
            let opts = PlayOptions { fades, ..PlayOptions::default() };
            Playback::new(first.clone(), &opts, &plan, first.sample_rate as f64).unwrap()
        }

        /// The script every pin plays, in callbacks of odd sizes: a lead-in, music, a pause,
        /// the resume, a seek, then on through the join to the end and past it.
        fn play(p: &Playback, format: OutFormat) -> u64 {
            let mut h = 0xcbf2_9ce4_8422_2325u64;
            let call = |frames: usize, idle: bool, h: &mut u64| {
                let mut data = vec![0xA5u8; frames * 2 * format.bytes()];
                let bufs = &mut [OutBuf { data: &mut data, channels: 2, format }];
                if idle {
                    p.shared().render_idle(bufs);
                } else {
                    p.shared().render(bufs);
                }
                fnv(h, &data);
                fnv(h, &p.position_secs().to_bits().to_le_bytes());
            };
            call(333, true, &mut h);
            for _ in 0..3 {
                call(511, false, &mut h);
            }
            p.set_paused(true);
            call(700, false, &mut h);
            p.set_paused(false);
            call(257, false, &mut h);
            assert!(p.seek(0.004));
            let mut n = 0;
            while !p.is_finished() {
                call(997, false, &mut h);
                n += 1;
                assert!(n < 1_000, "never finished");
            }
            call(512, false, &mut h);
            fnv(&mut h, &p.switches().to_le_bytes());
            h
        }

        #[test]
        fn dop_bytes_are_pinned() {
            let (a, b) = (dop_track(6_001, 0x1234_5678), dop_track(2_500, 0x9abc_def1));
            let mut got = Vec::new();
            for format in [OutFormat::I24Packed, OutFormat::I32 { bits: 32 }, OutFormat::I32 { bits: 24 }, OutFormat::F32] {
                let p = playback(&a, true);
                assert!(p.queue_next(b.clone()));
                got.push(play(&p, format));
            }
            const PINNED: [u64; 4] = [
                0x97a9_de0b_7448_0f30,
                0x54e4_6ff6_1022_be36,
                0xc2cb_c6a3_904e_18ea,
                0x3b1c_3c5f_9235_2fb2,
            ];
            assert_eq!(got, PINNED, "today's DoP bytes changed: {got:#018x?}");
        }

        #[test]
        fn pcm_bytes_are_pinned() {
            let (a, b) = (pcm_track(6_001, 0), pcm_track(2_500, 6_001));
            let mut got = Vec::new();
            for fades in [true, false] {
                for format in [OutFormat::I16, OutFormat::I24Packed, OutFormat::I32 { bits: 32 }, OutFormat::I32 { bits: 24 }, OutFormat::F32] {
                    let p = playback(&a, fades);
                    assert!(p.queue_next(b.clone()));
                    got.push(play(&p, format));
                }
            }
            const PINNED: [u64; 10] = [
                0x2a88_dcdd_7733_7070,
                0x0f82_58d0_63c5_ca96,
                0x9f04_873f_1ba3_41a2,
                0xf52d_06b7_0194_a23b,
                0xe4e5_fe53_a305_1f22,
                0xdd6b_d981_d2d0_7f6f,
                0x3f63_4f1c_f4ef_22fc,
                0x08c7_1357_f2cb_4776,
                0xb98b_46fb_8cc7_37f9,
                0xecee_57de_41a8_d810,
            ];
            // Fades go through the platform's `cosf`, whose last bit differs between libms:
            // those goldens hold on the Mac they were made on. Without fades it's plain
            // arithmetic, the same everywhere.
            if MADE_ON_THIS_HOST {
                assert_eq!(got, PINNED, "today's PCM bytes changed: {got:#018x?}");
            } else {
                assert_eq!(got[5..], PINNED[5..], "today's PCM bytes changed: {got:#018x?}");
            }
        }

        /// The goldens were made on an Apple silicon Mac; the ones that go through libm's
        /// transcendental functions only hold there.
        pub(super) const MADE_ON_THIS_HOST: bool = cfg!(all(target_os = "macos", target_arch = "aarch64"));
    }
}
