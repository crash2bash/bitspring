//! Linux output through ALSA.
//!
//! - **A sound card's own device** (`hw:CARD=…,DEV=…`) is Linux' bit-perfect path: we open
//!   the card directly, past PipeWire/PulseAudio, at the track's rate in the card's own
//!   integer format, so our samples reach the DAC unchanged. This is also what carries DoP.
//!   Only one app can hold such a device; PipeWire lets go of a card a few seconds after it
//!   last played something, so opening it is retried for a while before calling it busy.
//! - **System sound** (ALSA's `default`, i.e. PipeWire) mixes with every other app and plays
//!   wherever the system sends sound, Bluetooth included. It runs at the mixer's rate, so we
//!   resample to it ourselves.
//!
//! **Native DSD.** ALSA has sample formats for DSD itself (DSD_U8, DSD_U16_LE/BE,
//! DSD_U32_LE/BE). A card's own device offers one only where the kernel's driver knows the
//! DAC takes native DSD, and in the word layout that DAC wants. There we send the DSD bits as
//! they are, packed into that format's words, at the format's frame rate (DSD64 in 32-bit
//! words: 88.2 kHz). The engine plans such a playback as DoP (the same 16-bit payloads), and
//! the packer writes them into the words instead of into DoP frames.

use std::collections::HashMap;
use std::ffi::CString;
use std::ops::Deref;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc;
use std::sync::{Arc, Mutex, OnceLock};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use alsa::pcm::{Access, Format, HwParams, PCM};
use alsa::{Direction, ValueOr};
use anyhow::{Context, Result, anyhow, bail};

use crate::UserError;
use crate::channels::Speaker;
use crate::decode::Track;
use crate::output::{self, NativeWire, OutBuf, OutFormat, PlayOptions, Playback, SignalPath, StreamFormat, Transport};
use crate::rate::RateRange;
use crate::usb_audio::dsd::{DsdLayout, DsdRate, NativePacker, Trust};

/// Rates worth probing: every common rate of both families.
const RATES: [u32; 10] = [44_100, 48_000, 88_200, 96_000, 176_400, 192_000, 352_800, 384_000, 705_600, 768_000];

/// Card formats in order of preference: the widest integer first (what DAC chips take).
/// S24_LE is 24 bits in the low end of a 32-bit word, S32_LE the full word.
const HW_FORMATS: [(Format, OutFormat); 5] = [
    (Format::S32LE, OutFormat::I32 { bits: 32 }),
    (Format::S243LE, OutFormat::I24Packed),
    (Format::S24LE, OutFormat::I32 { bits: 24 }),
    (Format::S16LE, OutFormat::I16),
    (Format::FloatLE, OutFormat::F32),
];

/// ALSA's native DSD formats (see [`DsdLayout::ALSA`] for how each lays the bits out), the
/// widest word first: the fewest frames per second for a DSD rate.
const DSD_FORMATS: [(Format, DsdLayout); 5] = [
    (Format::DSDU32BE, DsdLayout::U32_BE),
    (Format::DSDU32LE, DsdLayout::U32_LE),
    (Format::DSDU16BE, DsdLayout::U16_BE),
    (Format::DSDU16LE, DsdLayout::U16_LE),
    (Format::DSDU8, DsdLayout::U8),
];

/// How sure we are of native DSD the kernel offers: the layout is the kernel driver's, not
/// a guess of ours (it offers a DSD format only for a DAC it has a rule for), so it is as
/// sure as the PCM formats it lists.
const KERNEL_TRUST: Trust = Trust::Confirmed;

/// DSD idle sent ahead of the music on a native stream, while the DAC switches to DSD and
/// locks (as our own USB driver does).
const NATIVE_LEAD_IN_MS: u32 = crate::usb_audio::dsd::profile::LEAD_IN_MS as u32;

/// The rate PipeWire mixes at unless told otherwise.
const SYSTEM_RATE: u32 = 48_000;

/// How long to keep trying a card another app (PipeWire) still holds. PipeWire closes a card
/// 5 s after its last sound by default.
const BUSY_WAIT: Duration = Duration::from_secs(7);

const SYSTEM_UID: &str = "alsa:default";

/// An output: a card's PCM device, or the system mixer.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Device {
    /// ALSA's `default` (PipeWire or PulseAudio, mixing with other apps).
    System,
    /// A card's own device, by the card's id string (stable across replugs, unlike its index)
    /// and the device number on the card.
    Hw { card: String, dev: u32 },
}

#[derive(Debug, Clone)]
pub struct DeviceInfo {
    pub device: Device,
    pub name: String,
    pub uid: String,
    pub transport: Transport,
    pub output_channels: u32,
    /// The rate the device runs at when we don't choose (the mixer's, or the card's highest).
    pub nominal_rate: f64,
    /// Rates the device takes untouched.
    pub rates: Vec<RateRange>,
    pub is_default: bool,
    /// DSD rates (1-bit Hz) the device takes natively, as of when it was listed.
    pub native: Vec<u32>,
}

impl DeviceInfo {
    /// What native DSD this output offers: how sure we are of it, and the DSD rates it
    /// carries, as of when it was listed. None where the kernel offers no DSD format.
    pub fn native_dsd(&self) -> Option<(Trust, Vec<u32>)> {
        (!self.native.is_empty()).then(|| (KERNEL_TRUST, self.native.clone()))
    }
}

/// What a card's device can do, found by opening it once. Kept, because the device can't be
/// opened again while we (or PipeWire) play on it.
#[derive(Debug, Clone)]
struct Caps {
    rates: Vec<u32>,
    max_channels: u32,
    /// An integer format of 24 bits or more exists (needed for DoP).
    wide_int: bool,
    /// The DSD rates the device takes natively in stereo, each with the format it takes it in
    /// (the widest word where it offers several), in [`DsdRate::ALL`]'s order.
    native: Vec<(DsdRate, DsdLayout)>,
}

fn caps_cache() -> &'static Mutex<HashMap<String, Caps>> {
    static CACHE: OnceLock<Mutex<HashMap<String, Caps>>> = OnceLock::new();
    CACHE.get_or_init(Default::default)
}

fn alsa_err(e: alsa::Error) -> anyhow::Error {
    match e.errno() {
        libc::EBUSY => UserError::DeviceBusy.into(),
        libc::ENOENT | libc::ENODEV => UserError::DeviceNotFound.into(),
        _ => anyhow!("ALSA: {e}"),
    }
}

impl Device {
    pub fn default_output() -> Result<Self> {
        Ok(Self::System)
    }

    fn uid(&self) -> String {
        match self {
            Self::System => SYSTEM_UID.into(),
            Self::Hw { card, dev } => format!("alsa:{card}:{dev}"),
        }
    }

    /// The ALSA name to open.
    fn pcm_name(&self) -> String {
        match self {
            Self::System => "default".into(),
            Self::Hw { card, dev } => format!("hw:CARD={card},DEV={dev}"),
        }
    }

    pub fn info(&self) -> Result<DeviceInfo> {
        let uid = self.uid();
        output_devices()?.into_iter().find(|d| d.uid == uid).ok_or_else(|| UserError::DeviceNotFound.into())
    }

    /// Can this device carry DoP for a `dsd_rate` stream: a card's own device at
    /// `dsd_rate / 16` with an integer format of at least 24 bits. (Whether the DAC decodes
    /// DoP can't be queried — that's the user's per-device switch.)
    pub fn supports_dop(&self, dsd_rate: u32) -> bool {
        self.probed().is_some_and(|caps| caps.wide_int && caps.rates.contains(&(dsd_rate / 16)))
    }

    /// The layout this device takes DSD at `dsd_rate` (1-bit Hz) natively in: a card's own
    /// device whose kernel driver offers a DSD format at that rate.
    pub fn native_layout(&self, dsd_rate: u32) -> Option<DsdLayout> {
        self.caps()?.native.iter().find(|(d, _)| d.hz() == dsd_rate).map(|&(_, l)| l)
    }

    /// The device carries DSD at `dsd_rate` (1-bit Hz) natively.
    pub fn carries_native(&self, dsd_rate: u32) -> bool {
        self.native_layout(dsd_rate).is_some()
    }

    /// A card's device's caps: as found when it was first opened, else opened now.
    fn probed(&self) -> Option<Caps> {
        let Self::Hw { .. } = self else { return None };
        // In its own statement, so the cache's lock is let go before `probe` takes it again.
        let cached = caps_cache().lock().unwrap().get(&self.uid()).cloned();
        cached.or_else(|| probe(self))
    }

    /// [`Device::probed`], else (a USB card another app holds: PipeWire, until it lets go) as
    /// the kernel lists it. For native DSD only: the listing's DSD rates are each a DSD
    /// format's own, while its PCM rates and widths come from different alt settings, so it
    /// can't say which rates take DoP.
    fn caps(&self) -> Option<Caps> {
        let Self::Hw { card, dev } = self else { return None };
        self.probed().or_else(|| usb_stream_caps(card, *dev))
    }
}

/// Open the device just to see what it can do (without blocking if another app has it).
fn probe(device: &Device) -> Option<Caps> {
    let pcm = PCM::new(&device.pcm_name(), Direction::Playback, true).ok()?;
    let hw = HwParams::any(&pcm).ok()?;
    hw.set_access(Access::RWInterleaved).ok()?;
    let rates: Vec<u32> = RATES.iter().copied().filter(|&r| hw.test_rate(r).is_ok()).collect();
    let wide_int = [Format::S32LE, Format::S243LE, Format::S24LE].iter().any(|&f| hw.test_format(f).is_ok());
    let max_channels = hw.get_channels_max().unwrap_or(2).clamp(1, 32);
    if rates.is_empty() {
        return None;
    }
    let native = if matches!(device, Device::Hw { .. }) { probe_native(&pcm) } else { Vec::new() };
    let caps = Caps { rates, max_channels, wide_int, native };
    caps_cache().lock().unwrap().insert(device.uid(), caps.clone());
    Some(caps)
}

/// The DSD rates the device takes natively in stereo, each in the first of [`DSD_FORMATS`]
/// that takes it (at its own frame rate: the DSD rate over the word's bits).
fn probe_native(pcm: &PCM) -> Vec<(DsdRate, DsdLayout)> {
    // A space per format, each stereo: setting one format narrows what the others could take.
    let spaces: Vec<(HwParams, DsdLayout)> = DSD_FORMATS
        .iter()
        .filter_map(|&(format, layout)| {
            let hw = HwParams::any(pcm).ok()?;
            hw.set_access(Access::RWInterleaved).ok()?;
            hw.set_format(format).ok()?;
            hw.set_channels(2).ok()?;
            Some((hw, layout))
        })
        .collect();
    DsdRate::ALL
        .iter()
        .filter_map(|&d| spaces.iter().find(|(hw, l)| hw.test_rate(l.frame_rate(d)).is_ok()).map(|(_, l)| (d, *l)))
        .collect()
}

/// A USB card's device `dev` as the kernel lists it (`/proc/asound/<card>/stream<dev>`, the
/// card by its id): readable even while another app has the card open.
fn usb_stream_caps(card: &str, dev: u32) -> Option<Caps> {
    let text = std::fs::read_to_string(format!("/proc/asound/{card}/stream{dev}")).ok()?;
    parse_stream_caps(&text)
}

/// [`usb_stream_caps`] from the file's text. Each alt setting lists its formats, then its
/// channels and rates; an alt's DSD formats get its rates as frame rates (as ALSA counts them
/// for a DSD format), its PCM formats as sample rates.
fn parse_stream_caps(text: &str) -> Option<Caps> {
    // Only the "Playback:" part: capture interfaces come after it.
    let playback = text.split("Capture:").next()?;
    let mut rates = Vec::new();
    let mut max_channels = 2;
    let mut wide_int = false;
    let mut native: Vec<(DsdRate, DsdLayout)> = Vec::new();
    // Preference among DSD formats: the order of ALSA's list (widest word first).
    let rank = |l: DsdLayout| DsdLayout::ALSA.iter().position(|&(_, a)| a == l);
    // The alt setting read now: its PCM formats exist, its DSD layouts, its channels.
    let (mut pcm, mut dsd, mut channels) = (true, Vec::<DsdLayout>::new(), 2u32);
    for line in playback.lines().map(str::trim) {
        if let Some(list) = line.strip_prefix("Rates:") {
            for r in list.split(',').filter_map(|r| r.trim().parse::<u32>().ok()) {
                if pcm && RATES.contains(&r) && !rates.contains(&r) {
                    rates.push(r);
                }
                for &layout in dsd.iter().filter(|_| channels == 2) {
                    let Some(&d) = DsdRate::ALL.iter().find(|&&d| layout.frame_rate(d) == r) else { continue };
                    match native.iter_mut().find(|(n, _)| *n == d) {
                        Some((_, had)) if rank(layout) < rank(*had) => *had = layout,
                        Some(_) => {}
                        None => native.push((d, layout)),
                    }
                }
            }
        } else if let Some(c) = line.strip_prefix("Channels:") {
            channels = c.trim().parse().unwrap_or(2);
            if pcm {
                max_channels = max_channels.max(channels);
            }
        } else if let Some(f) = line.strip_prefix("Format:") {
            // (Names separated by spaces, commas, or both.)
            let names: Vec<&str> = f.split(|c: char| c == ',' || c.is_whitespace()).filter(|n| !n.is_empty()).collect();
            dsd = names.iter().filter_map(|n| DsdLayout::from_alsa(n)).collect();
            pcm = names.iter().any(|n| DsdLayout::from_alsa(n).is_none());
            channels = 2;
            wide_int |= pcm && names.iter().any(|n| matches!(*n, "S32_LE" | "S24_3LE" | "S24_LE"));
        }
    }
    rates.sort_unstable();
    native.sort_unstable_by_key(|&(d, _)| DsdRate::ALL.iter().position(|&a| a == d));
    (!rates.is_empty()).then_some(Caps { rates, max_channels, wide_int, native })
}

fn exact(hz: u32) -> RateRange {
    RateRange { min: hz as f64, max: hz as f64 }
}

fn system_info(is_default: bool) -> DeviceInfo {
    DeviceInfo {
        device: Device::System,
        name: "System sound".into(),
        uid: SYSTEM_UID.into(),
        // PipeWire mixes: never bit-perfect, whatever it plays on.
        transport: Transport::Virtual,
        output_channels: 2,
        nominal_rate: SYSTEM_RATE as f64,
        rates: vec![exact(SYSTEM_RATE)],
        is_default,
        native: Vec::new(),
    }
}

/// Is a sound server (PipeWire/PulseAudio) running? Then `default` goes through it.
fn sound_server() -> bool {
    let dir = std::env::var_os("XDG_RUNTIME_DIR").map(std::path::PathBuf::from);
    dir.is_some_and(|d| d.join("pipewire-0").exists() || d.join("pulse/native").exists())
}

pub fn output_devices() -> Result<Vec<DeviceInfo>> {
    let mut out = Vec::new();
    let mut usb_seen = false;
    for card in alsa::card::Iter::new().filter_map(Result::ok) {
        let index = card.get_index();
        let Ok(ctl) = alsa::ctl::Ctl::from_card(&card, false) else { continue };
        let Ok(card_info) = ctl.card_info() else { continue };
        let card_id = card_info.get_id().unwrap_or_default().to_string();
        let card_name = card_info.get_name().unwrap_or_default().trim().to_string();
        let driver = card_info.get_driver().unwrap_or_default().to_string();
        let usb = driver == "USB-Audio" || std::path::Path::new(&format!("/proc/asound/card{index}/usbid")).exists();
        let devs: Vec<(u32, String)> = alsa::ctl::DeviceIter::new(&ctl)
            .filter_map(|dev| {
                let info = ctl.pcm_info(dev as u32, 0, Direction::Playback).ok()?;
                Some((dev as u32, info.get_name().unwrap_or_default().trim().to_string()))
            })
            .collect();
        let several = devs.len() > 1;
        for (dev, pcm_name) in devs {
            let device = Device::Hw { card: card_id.clone(), dev };
            let uid = device.uid();
            let lname = format!("{card_name} {pcm_name}").to_lowercase();
            let hdmi = lname.contains("hdmi") || lname.contains("displayport") || lname.contains(" dp");
            let transport = if usb {
                Transport::Usb
            } else if hdmi {
                Transport::Hdmi
            } else {
                Transport::BuiltIn
            };
            let cached = caps_cache().lock().unwrap().get(&uid).cloned();
            let caps = cached.or_else(|| probe(&device)).or_else(|| if usb { usb_stream_caps(&format!("card{index}"), dev) } else { None });
            // An HDMI port with nothing plugged in (or a device that won't open) has no rates.
            let Some(caps) = caps else { continue };
            let name = match transport {
                Transport::Usb => card_name.clone(),
                Transport::BuiltIn => "Built-in speakers / headphones".into(),
                _ if several => format!("{card_name} — {pcm_name}"),
                _ => card_name.clone(),
            };
            usb_seen |= usb;
            out.push(DeviceInfo {
                device,
                uid,
                name: if name.is_empty() { "Audio device".into() } else { name },
                transport,
                output_channels: caps.max_channels.max(2),
                nominal_rate: *caps.rates.last().unwrap() as f64,
                rates: caps.rates.iter().copied().map(exact).collect(),
                is_default: false,
                native: caps.native.iter().map(|(d, _)| d.hz()).collect(),
            });
        }
    }
    // Built-in "speakers / headphones" twice (the Deck's card has several devices) reads as
    // a duplicate: number them.
    let builtin = out.iter().filter(|d| d.transport == Transport::BuiltIn).count();
    if builtin > 1 {
        for (n, d) in out.iter_mut().filter(|d| d.transport == Transport::BuiltIn).enumerate() {
            d.name = format!("{} {}", d.name, n + 1);
        }
    }
    // Default: a USB DAC when one is plugged in (that's why it's plugged in), else the system.
    if sound_server() || out.is_empty() {
        out.insert(0, system_info(!usb_seen));
    }
    if let Some(d) = out.iter_mut().find(|d| d.transport == Transport::Usb) {
        d.is_default = true;
    } else if !out.iter().any(|d| d.is_default) {
        if let Some(d) = out.first_mut() {
            d.is_default = true;
        }
    }
    Ok(out)
}

// ---------------------------------------------------------------------------------------------
// Playback
// ---------------------------------------------------------------------------------------------

/// What the stream thread got the device to run in.
struct Negotiated {
    rate: f64,
    format: OutFormat,
    physical: StreamFormat,
    channels: usize,
    speakers: Option<Vec<Speaker>>,
}

pub struct Player {
    device: Device,
    playback: Arc<Playback>,
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
    /// Why the stream thread stopped early (device unplugged), if it did.
    failure: Arc<Mutex<Option<UserError>>>,
    pub path: SignalPath,
}

impl Deref for Player {
    type Target = Playback;
    fn deref(&self) -> &Playback {
        &self.playback
    }
}

impl Player {
    pub fn start(device: Device, track: Arc<Track>, opts: &PlayOptions) -> Result<Self> {
        let info = device.info()?;
        // A card's own device is always ours alone; the system mixer never is.
        let exclusive = matches!(device, Device::Hw { .. });
        let opts = &PlayOptions { exclusive, ..opts.clone() };
        let wire_dsd = output::wire_dsd_rate(&track, opts);
        // Native where the listener chose it and the kernel offers a DSD format at the rate. In
        // Native a rate it doesn't carry goes to PCM, never to DoP.
        let native = if opts.native_dsd { wire_dsd.and_then(|hz| Some((device.native_layout(hz)?, DsdRate::from_hz(hz)?))) } else { None };
        let dop_ok = !opts.native_dsd && wire_dsd.is_some_and(|r| device.supports_dop(r));
        // Native DSD is stereo (the app plays multichannel DSD as PCM in Native).
        let wide = native.is_none() && exclusive && track.channels > 2 && info.output_channels > 2;
        let open_channels = if wide { info.output_channels as usize } else { 2 };
        let speakers = crate::channels::default_layout(open_channels);
        // The plan sees a native wire as a DoP wire at its payload rate (DSD/16): the same
        // frames, packed into the DSD format's words at the end instead of into DoP frames.
        let planned = native.and_then(|(_, dsd)| {
            let with = [RateRange::exact(f64::from(dsd.payload_frames_per_sec()))];
            output::plan(&track, opts, &with, &info.name, true, &speakers).ok().filter(|p| p.dop)
        });
        let native = native.filter(|_| planned.is_some());
        // A DSD file opened for the native wire, or PCM to be encoded for it, that the device
        // can't take natively: the app plays it again as PCM (planned without DoP, a DSD file
        // would only fail as DoP refused, and PCM would lose its encoder without a word).
        if opts.native_dsd && native.is_none() && wire_dsd.is_some() {
            let dsd = wire_dsd.map_or_else(|| "DSD".to_string(), crate::dsd::dsd_name);
            bail!(UserError::NativeRefused { device: info.name.trim().to_string(), dsd, remembered: false });
        }
        let mut plan = match planned {
            Some(p) => p,
            None => output::plan(&track, opts, &info.rates, &info.name, dop_ok, &speakers)?,
        };
        // What the device runs at: a native format's frame rate, else the plan's.
        let wire = native.map(|(layout, dsd)| Wire::Native { layout, frame_rate: layout.frame_rate(dsd) });

        let (fmt_tx, fmt_rx) = mpsc::sync_channel::<Result<Negotiated>>(1);
        let (pb_tx, pb_rx) = mpsc::sync_channel::<Option<Arc<Playback>>>(1);
        let stop = Arc::new(AtomicBool::new(false));
        let failure = Arc::new(Mutex::new(None));
        let thread = {
            let dev = device.clone();
            let wire = wire.unwrap_or(Wire::Pcm { rate: plan.target as u32, dop: plan.dop });
            let (stop, failure) = (stop.clone(), failure.clone());
            std::thread::Builder::new().name("hifi-alsa".into()).spawn(move || {
                if let Err(e) = stream_thread(&dev, wire, open_channels, &fmt_tx, &pb_rx, &stop) {
                    // Before negotiation the error goes back to `start`; after, it's a failure.
                    let msg = UserError::of(&e);
                    if fmt_tx.try_send(Err(e)).is_err() {
                        *failure.lock().unwrap() = Some(msg);
                    }
                }
            })?
        };
        let neg = match fmt_rx.recv() {
            Ok(Ok(n)) => n,
            Ok(Err(e)) => {
                let _ = thread.join();
                // The device didn't take the DSD format as listed (format, stereo, rate): PCM
                // this time, as the app plays the file again on `NativeRefused`. Not when the
                // device itself is the trouble (gone, held by another app).
                let gone = matches!(
                    e.downcast_ref::<UserError>(),
                    Some(UserError::DeviceBusy | UserError::DeviceNotFound | UserError::DeviceUnplugged | UserError::DeviceStalled)
                );
                if let Some((layout, dsd)) = native.filter(|_| !gone) {
                    log::warn!("ALSA: {} didn't open native {dsd} as {}: {e:#}; PCM this time", info.name.trim(), layout.name());
                    let dsd = crate::dsd::dsd_name(dsd.hz());
                    bail!(UserError::NativeRefused { device: info.name.trim().to_string(), dsd, remembered: false });
                }
                return Err(e);
            }
            Err(_) => {
                let _ = thread.join();
                bail!("audio thread ended unexpectedly");
            }
        };
        let abort = |pb_tx: &mpsc::SyncSender<Option<Arc<Playback>>>, thread: JoinHandle<()>| {
            let _ = pb_tx.send(None);
            let _ = thread.join();
        };
        if native.is_none() && plan.dop && (!neg.format.carries_dop() || neg.format == OutFormat::F32 || (neg.rate - plan.target).abs() >= 0.5) {
            abort(&pb_tx, thread);
            return Err(output::dop_error(&info.name, (plan.target * 16.0).round() as u32));
        }
        // The card said where its channels go, or took fewer than asked: plan for what it has.
        // (A native stream opens in stereo or not at all.)
        let actual = neg.speakers.clone().unwrap_or_else(|| crate::channels::default_layout(neg.channels));
        if native.is_none() && actual != speakers {
            match output::plan(&track, opts, &info.rates, &info.name, dop_ok, &actual) {
                Ok(p) => plan = p,
                Err(e) => {
                    abort(&pb_tx, thread);
                    return Err(e);
                }
            }
        }
        // The engine runs a native playback at its payload rate; the device at the format's.
        let rate = if native.is_some() { plan.target } else { neg.rate };
        let mut path = output::signal_path(&track, opts, &plan, rate, Some(neg.physical), neg.format, exclusive, info.transport);
        if let Some((layout, dsd)) = native {
            let confirmed = KERNEL_TRUST == Trust::Confirmed;
            path.native = Some(NativeWire { layout, dsd, confirmed, perfect: path.bit_perfect });
            // Bit-perfect is said only where the layout is confirmed on this DAC.
            path.bit_perfect &= confirmed;
            log::info!("ALSA: native {dsd} on {} as {} at {} Hz", info.name.trim(), layout.name(), neg.rate);
        }
        let playback = match Playback::new(track, opts, &plan, rate) {
            Ok(p) => Arc::new(p),
            Err(e) => {
                abort(&pb_tx, thread);
                return Err(e);
            }
        };
        let _ = pb_tx.send(Some(playback.clone()));
        Ok(Self { device, playback, stop, thread: Some(thread), failure, path })
    }

    pub fn device(&self) -> Device {
        self.device.clone()
    }

    /// The device went away mid-stream (unplugged).
    pub fn output_error(&self) -> Option<UserError> {
        self.failure.lock().unwrap().clone()
    }
}

impl Drop for Player {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Release);
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
        // `playback` drops after this, joining the render thread.
    }
}

/// Open the PCM, waiting a while if PipeWire still holds the card.
fn open(device: &Device, stop: &AtomicBool) -> Result<PCM> {
    let name = CString::new(device.pcm_name())?;
    let deadline = Instant::now() + BUSY_WAIT;
    loop {
        match PCM::open(&name, Direction::Playback, false) {
            Ok(p) => return Ok(p),
            Err(e) if e.errno() == libc::EBUSY && Instant::now() < deadline && !stop.load(Ordering::Acquire) => {
                std::thread::sleep(Duration::from_millis(250));
            }
            Err(e) => return Err(alsa_err(e)),
        }
    }
}

fn speaker_of(p: alsa::pcm::ChmapPosition) -> Speaker {
    use alsa::pcm::ChmapPosition as P;
    match p {
        P::FL | P::Mono => Speaker::FrontLeft,
        P::FR => Speaker::FrontRight,
        P::FC => Speaker::FrontCenter,
        P::LFE => Speaker::Lfe,
        P::RL => Speaker::BackLeft,
        P::RR => Speaker::BackRight,
        P::FLC => Speaker::FrontLeftCenter,
        P::FRC => Speaker::FrontRightCenter,
        P::RC => Speaker::BackCenter,
        P::SL => Speaker::SideLeft,
        P::SR => Speaker::SideRight,
        _ => Speaker::Other,
    }
}

/// What the stream thread opens the device for.
#[derive(Debug, Clone, Copy)]
enum Wire {
    /// PCM samples at `rate` Hz (DoP words where `dop`).
    Pcm { rate: u32, dop: bool },
    /// Native DSD in `layout`'s ALSA format, stereo, at `frame_rate` words per second.
    Native { layout: DsdLayout, frame_rate: u32 },
}

impl Wire {
    fn rate(self) -> u32 {
        match self {
            Self::Pcm { rate, .. } | Self::Native { frame_rate: rate, .. } => rate,
        }
    }
}

/// Set the hardware up: `target` Hz, the best format, `channels` (or what the card has).
fn configure(pcm: &PCM, exclusive: bool, wire: Wire, channels: usize) -> Result<(OutFormat, u32, usize)> {
    let target = wire.rate();
    let hw = HwParams::any(pcm).map_err(alsa_err)?;
    hw.set_access(Access::RWInterleaved).map_err(alsa_err)?;
    // A card's device must not convert anything behind our back.
    if exclusive {
        let _ = hw.set_rate_resample(false);
    }
    if let Wire::Native { layout, .. } = wire {
        // Exactly this format, stereo, at exactly the frame rate: anything else is noise.
        let format = DSD_FORMATS.iter().find(|(_, l)| *l == layout).map(|&(f, _)| f).ok_or(UserError::FormatRefused)?;
        hw.set_format(format).map_err(|_| UserError::FormatRefused)?;
        hw.set_channels(2).map_err(|_| UserError::FormatRefused)?;
        hw.set_rate(target, ValueOr::Nearest).map_err(|_| UserError::RateRefused { khz: target as f64 / 1000.0 })?;
        let _ = hw.set_buffer_time_near(200_000, ValueOr::Nearest);
        let _ = hw.set_period_time_near(20_000, ValueOr::Nearest);
        pcm.hw_params(&hw).map_err(alsa_err)?;
        let rate = pcm.hw_params_current().and_then(|h| h.get_rate()).map_err(alsa_err)?;
        // (No sample format: the packer writes the words. This one stands in for the path.)
        return Ok((OutFormat::I32 { bits: 32 }, rate, 2));
    }
    let dop = matches!(wire, Wire::Pcm { dop: true, .. });
    let format = if exclusive {
        HW_FORMATS
            .iter()
            .filter(|(_, out)| !dop || (out.carries_dop() && *out != OutFormat::F32))
            .find(|(f, _)| hw.test_format(*f).is_ok())
            .copied()
            .ok_or(UserError::FormatRefused)?
    } else {
        (Format::FloatLE, OutFormat::F32)
    };
    hw.set_format(format.0).map_err(alsa_err)?;
    let channels = hw.set_channels_near(channels as u32).map_err(alsa_err)? as usize;
    if exclusive {
        hw.set_rate(target, ValueOr::Nearest).map_err(|_| UserError::RateRefused { khz: target as f64 / 1000.0 })?;
    } else {
        hw.set_rate_near(target, ValueOr::Nearest).map_err(alsa_err)?;
    }
    // ~200 ms of buffer in ~20 ms periods: safe on a busy handheld, quick enough for seeking.
    let _ = hw.set_buffer_time_near(200_000, ValueOr::Nearest);
    let _ = hw.set_period_time_near(20_000, ValueOr::Nearest);
    pcm.hw_params(&hw).map_err(alsa_err)?;
    let rate = pcm.hw_params_current().and_then(|h| h.get_rate()).map_err(alsa_err)?;
    Ok((format.1, rate, channels))
}

/// Ask the kernel for realtime scheduling (works when the user may: rtkit limits, audio
/// group); playback works without it, just with less margin under load.
fn realtime() {
    // SAFETY: plain syscall on the calling thread with a valid param struct.
    unsafe {
        let param = libc::sched_param { sched_priority: 20 };
        if libc::pthread_setschedparam(libc::pthread_self(), libc::SCHED_FIFO, &param) != 0 {
            let _ = libc::setpriority(libc::PRIO_PROCESS, 0, -11);
        }
    }
}

/// Open the device, negotiate the format, report it, then feed the device until `stop`.
fn stream_thread(
    device: &Device,
    wire: Wire,
    channels: usize,
    fmt_tx: &mpsc::SyncSender<Result<Negotiated>>,
    pb_rx: &mpsc::Receiver<Option<Arc<Playback>>>,
    stop: &AtomicBool,
) -> Result<()> {
    let exclusive = matches!(device, Device::Hw { .. });
    let target = wire.rate();
    let pcm = open(device, stop)?;
    let (format, rate, channels) = configure(&pcm, exclusive, wire, channels)?;
    if exclusive && rate != target {
        bail!(UserError::RateRefused { khz: target as f64 / 1000.0 });
    }
    let speakers = pcm
        .get_chmap()
        .ok()
        .map(|m| Vec::<alsa::pcm::ChmapPosition>::from(&m).into_iter().map(speaker_of).collect::<Vec<_>>())
        .filter(|s| s.len() == channels && channels > 2);
    let native = match wire {
        Wire::Native { layout, .. } => Some(layout),
        Wire::Pcm { .. } => None,
    };
    let physical = StreamFormat {
        sample_rate: rate as f64,
        bits: match native {
            // A native stream's words: what goes over the wire.
            Some(layout) => 8 * layout.subslot_bytes() as u32,
            None if format == OutFormat::F32 => 32,
            None => format.bits(),
        },
        float: native.is_none() && format == OutFormat::F32,
        channels: channels as u32,
        non_mixable: exclusive,
    };
    if fmt_tx.send(Ok(Negotiated { rate: rate as f64, format, physical, channels, speakers })).is_err() {
        return Ok(());
    }
    let Ok(Some(playback)) = pb_rx.recv() else { return Ok(()) };
    realtime();

    let (_, period) = pcm.get_params().unwrap_or((0, 1024));
    let period = (period as usize).clamp(64, 16_384);
    let frame_bytes = channels * native.map_or(format.bytes(), |l| l.subslot_bytes());
    let mut scratch = vec![0u8; period * frame_bytes];
    let io = pcm.io_bytes();
    let mut stalls = 0;
    // Write `scratch` whole (unless stopped), through underruns and suspends.
    let mut write = |scratch: &[u8]| -> Result<()> {
        let mut done = 0;
        while done < period {
            if stop.load(Ordering::Acquire) {
                break;
            }
            match io.writei(&scratch[done * frame_bytes..]) {
                Ok(n) => {
                    done += n;
                    stalls = 0;
                }
                // EPIPE (underrun) and ESTRPIPE (suspend): prepare and carry on.
                Err(e) if matches!(e.errno(), libc::EPIPE | libc::ESTRPIPE | libc::EINTR) => {
                    stalls += 1;
                    if stalls > 50 {
                        return Err(UserError::DeviceStalled.into());
                    }
                    pcm.try_recover(e, true).map_err(alsa_err).context(UserError::DeviceUnplugged)?;
                }
                Err(e) => return Err(alsa_err(e)).context(UserError::DeviceUnplugged),
            }
        }
        Ok(())
    };
    if let Some(layout) = native {
        let shared = playback.shared();
        // Before the first render: the playback ends only once its last byte went out.
        shared.mark_native();
        let mut packer = NativePacker::new(layout, channels);
        // DSD silence first, while the DAC switches to DSD and locks.
        scratch.fill(layout.idle());
        let lead_in = (rate as usize * NATIVE_LEAD_IN_MS as usize / 1000).div_ceil(period);
        for _ in 0..lead_in {
            if stop.load(Ordering::Acquire) {
                break;
            }
            write(&scratch)?;
        }
        while !stop.load(Ordering::Acquire) {
            // Every byte idle, then the music packed in: what isn't music stays DSD silence.
            scratch.fill(layout.idle());
            shared.render_native(&mut scratch, &mut packer);
            write(&scratch)?;
        }
    } else {
        while !stop.load(Ordering::Acquire) {
            playback.shared().render(&mut [OutBuf { data: &mut scratch, channels, format }]);
            write(&scratch)?;
        }
    }
    let _ = pcm.drop();
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Our format table names each ALSA format as alsa-lib does, with the layout
    /// [`DsdLayout::ALSA`] gives that name (whose packing tests run on every platform).
    #[test]
    fn dsd_formats_are_alsas() {
        assert_eq!(DSD_FORMATS.len(), DsdLayout::ALSA.len());
        for (format, layout) in DSD_FORMATS {
            assert_eq!(DsdLayout::from_alsa(&format.to_string()), Some(layout), "{format}");
        }
    }

    /// A card listing a PCM alt and a native DSD alt, as `/proc/asound/cardN/stream0` shows
    /// it: the DSD alt's frame rates are DSD rates, never PCM rates.
    #[test]
    fn stream_caps_keep_dsd_alts_apart() {
        let text = "\
Some DAC at usb-0000:00:14.0-1, high speed : USB Audio

Playback:
  Status: Stop
  Interface 1
    Altset 1
    Format: S32_LE
    Channels: 2
    Endpoint: 0x01 (1 OUT) (ASYNC)
    Rates: 44100, 48000, 88200, 96000, 176400, 192000, 352800, 384000
    Bits: 32
  Interface 1
    Altset 2
    Format: DSD_U32_BE
    Channels: 2
    Endpoint: 0x01 (1 OUT) (ASYNC)
    Rates: 88200, 96000, 176400, 192000, 352800, 384000, 705600, 768000
    Bits: 32

Capture:
  Interface 2
    Altset 1
    Format: S24_3LE
    Channels: 8
    Rates: 1536000
";
        let caps = parse_stream_caps(text).unwrap();
        assert_eq!(caps.rates, [44_100, 48_000, 88_200, 96_000, 176_400, 192_000, 352_800, 384_000]);
        assert_eq!(caps.max_channels, 2);
        assert!(caps.wide_int);
        let u32_be = |rates: &[DsdRate]| rates.iter().map(|&d| (d, DsdLayout::U32_BE)).collect::<Vec<_>>();
        assert_eq!(
            caps.native,
            u32_be(&[DsdRate::DSD64, DsdRate::DSD128, DsdRate::DSD256, DsdRate::DSD512, DsdRate::DSD64_48K, DsdRate::DSD128_48K, DsdRate::DSD256_48K, DsdRate::DSD512_48K]),
        );

        // One alt carrying both 32-bit PCM and DSD: its rates count for both. The kernel may
        // separate the names with spaces, or commas.
        for formats in ["S32_LE DSD_U32_BE", "S32_LE, DSD_U32_BE"] {
            let both = format!("Playback:\n  Interface 1\n    Altset 1\n    Format: {formats}\n    Channels: 2\n    Rates: 88200, 176400\n");
            let caps = parse_stream_caps(&both).unwrap();
            assert_eq!(caps.rates, [88_200, 176_400], "{formats}");
            assert!(caps.wide_int, "{formats}");
            assert_eq!(caps.native, u32_be(&[DsdRate::DSD64, DsdRate::DSD128]), "{formats}");
        }

        // 8-bit words run at the DSD rate over 8; PCM alone has no native DSD.
        let u8 = "Playback:\n  Interface 1\n    Altset 1\n    Format: S16_LE\n    Channels: 2\n    Rates: 44100\n  Interface 1\n    Altset 2\n    Format: DSD_U8\n    Channels: 2\n    Rates: 352800\n";
        let caps = parse_stream_caps(u8).unwrap();
        assert_eq!(caps.rates, [44_100]);
        assert!(!caps.wide_int);
        assert_eq!(caps.native, [(DsdRate::DSD64, DsdLayout::U8)]);
        assert!(parse_stream_caps("Playback:\n    Format: S16_LE\n    Channels: 2\n    Rates: 48000\n").unwrap().native.is_empty());

        // Two layouts: each rate in the widest word that carries it.
        let two = "Playback:\n    Format: DSD_U8\n    Channels: 2\n    Rates: 352800, 705600\n    Format: DSD_U32_BE\n    Channels: 2\n    Rates: 88200\n    Format: S32_LE\n    Channels: 2\n    Rates: 44100\n";
        assert_eq!(parse_stream_caps(two).unwrap().native, [(DsdRate::DSD64, DsdLayout::U32_BE), (DsdRate::DSD128, DsdLayout::U8)]);
    }
}
