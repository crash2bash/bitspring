//! Windows output through WASAPI.
//!
//! - **Exclusive mode** (the default) is Windows' bit-perfect path: the Windows mixer is
//!   bypassed, the DAC runs at the track's rate in its own integer format (32 or 24 bit), and
//!   our samples reach it unchanged. This is also what carries DoP.
//! - **Shared mode** goes through the Windows mixer at the rate set in Sound settings, so we
//!   resample to it ourselves (with our own resampler rather than Windows').
//!
//! WASAPI objects belong to the COM apartment of the thread that made them, so everything a
//! stream needs is created and used on its own "hifi-wasapi" thread.

use std::ops::Deref;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc;
use std::sync::{Arc, Mutex};
use std::thread::JoinHandle;
use std::time::Instant;

use anyhow::{Context, Result, anyhow, bail};
use wasapi::{DeviceState, Direction, SampleType, StreamMode, WasapiError, WaveFormat};
use windows::Win32::Devices::FunctionDiscovery::PKEY_Device_EnumeratorName;
use windows::Win32::Media::Audio::{
    AUDCLNT_E_BUFFER_SIZE_NOT_ALIGNED, AUDCLNT_E_DEVICE_IN_USE, AUDCLNT_E_EXCLUSIVE_MODE_NOT_ALLOWED,
    AUDCLNT_E_UNSUPPORTED_FORMAT,
};
use windows::Win32::System::Com::CoTaskMemFree;
use windows::Win32::System::Com::STGM_READ;
use windows::Win32::System::Threading::AvSetMmThreadCharacteristicsW;
use windows::Win32::System::Com::StructuredStorage::PropVariantToStringAlloc;
use windows::core::w;

use crate::channels::Speaker;
use crate::UserError;
use crate::decode::Track;
use crate::output::{self, OutBuf, OutFormat, PlayOptions, Playback, ReleasedWatch, SignalPath, StreamFormat, Transport};
use crate::rate::RateRange;

/// Rates worth probing: every common rate of both families.
const RATES: [u32; 10] = [44_100, 48_000, 88_200, 96_000, 176_400, 192_000, 352_800, 384_000, 705_600, 768_000];

/// Exclusive formats in order of preference: integer before float (what DAC chips take), then
/// the widest. 24-in-32 is MSB-aligned, so it takes the same 32-bit words as true 32-bit.
const EXCLUSIVE_FORMATS: [(usize, usize, SampleType, OutFormat); 5] = [
    (32, 32, SampleType::Int, OutFormat::I32 { bits: 32 }),
    (32, 24, SampleType::Int, OutFormat::I32 { bits: 32 }),
    (24, 24, SampleType::Int, OutFormat::I24Packed),
    (16, 16, SampleType::Int, OutFormat::I16),
    (32, 32, SampleType::Float, OutFormat::F32),
];

/// Make sure this thread can talk to COM. A thread that is already in a single-threaded
/// apartment (the UI thread) says so with an error, and works as it is.
fn com() {
    let _ = wasapi::initialize_mta();
}

fn wasapi_err(e: WasapiError) -> anyhow::Error {
    if let WasapiError::Windows(w) = &e {
        let code = w.code();
        if code == AUDCLNT_E_DEVICE_IN_USE {
            return UserError::DeviceBusy.into();
        }
        if code == AUDCLNT_E_EXCLUSIVE_MODE_NOT_ALLOWED {
            return UserError::ExclusiveDisabled.into();
        }
        if code == AUDCLNT_E_UNSUPPORTED_FORMAT {
            return UserError::FormatRefused.into();
        }
    }
    anyhow!("WASAPI: {e}")
}

#[derive(Debug, Clone)]
pub struct DeviceInfo {
    pub device: Device,
    pub name: String,
    pub uid: String,
    pub transport: Transport,
    pub output_channels: u32,
    /// Where the mixer's channels go (Sound settings → device → Configure speakers), as a
    /// WAVE channel mask.
    pub channel_mask: u32,
    /// Rate of the Windows mixer (Sound settings → device → Format).
    pub nominal_rate: f64,
    /// Rates the device accepts in exclusive mode (or just the mixer rate, if none).
    pub rates: Vec<RateRange>,
    pub is_default: bool,
}

/// An output endpoint, by its WASAPI id (stable across reboots and replugs).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Device {
    pub id: String,
}

fn exact(hz: u32) -> RateRange {
    RateRange { min: hz as f64, max: hz as f64 }
}

impl Device {
    pub fn default_output() -> Result<Self> {
        com();
        let e = wasapi::DeviceEnumerator::new().map_err(wasapi_err)?;
        let d = e.get_default_device(Direction::Render).map_err(wasapi_err)?;
        Ok(Self { id: d.get_id().map_err(wasapi_err)? })
    }

    fn open(&self) -> Result<wasapi::Device> {
        com();
        let e = wasapi::DeviceEnumerator::new().map_err(wasapi_err)?;
        e.get_device(&self.id).map_err(|_| UserError::DeviceNotFound.into())
    }

    pub fn info(&self) -> Result<DeviceInfo> {
        let d = self.open()?;
        let default = Self::default_output().ok();
        let name = d.get_friendlyname().unwrap_or_else(|_| "Audio device".into());
        let client = d.get_iaudioclient().map_err(wasapi_err)?;
        let mix = client.get_mixformat().map_err(wasapi_err)?;
        let probe = |hz: u32| exclusive_format(&client, hz, 2, None, false).is_some();
        let mut rates: Vec<RateRange> = RATES.iter().copied().filter(|&hz| probe(hz)).map(exact).collect();
        if rates.is_empty() {
            rates.push(exact(mix.get_samplespersec()));
        }
        Ok(DeviceInfo {
            device: self.clone(),
            transport: transport(&d, &name),
            output_channels: mix.get_nchannels() as u32,
            channel_mask: mix.get_dwchannelmask(),
            nominal_rate: mix.get_samplespersec() as f64,
            rates,
            is_default: default.as_ref() == Some(self),
            uid: self.id.clone(),
            name,
        })
    }

    /// Can this device carry DoP for a `dsd_rate` stream: exclusive mode at `dsd_rate / 16`
    /// with an integer format of at least 24 bits. (Whether the DAC decodes DoP can't be
    /// queried — that's the user's per-device switch.)
    pub fn supports_dop(&self, dsd_rate: u32) -> bool {
        let Ok(d) = self.open() else { return false };
        let Ok(client) = d.get_iaudioclient() else { return false };
        exclusive_format(&client, dsd_rate / 16, 2, None, true).is_some()
    }

    /// It is there to play on: plugged in and switched on.
    fn present(&self) -> bool {
        self.open().is_ok_and(|d| matches!(d.get_state(), Ok(DeviceState::Active)))
    }
}

/// The best exclusive format at `hz` with `channels` (placed as `mask` says, else the usual
/// way). `dop`: only integer formats of 24 bits or more.
fn exclusive_format(client: &wasapi::AudioClient, hz: u32, channels: usize, mask: Option<u32>, dop: bool) -> Option<(WaveFormat, OutFormat)> {
    EXCLUSIVE_FORMATS
        .iter()
        .filter(|(_, valid, kind, _)| !dop || (*kind == SampleType::Int && *valid >= 24))
        .find_map(|&(store, valid, kind, out)| {
            let wf = WaveFormat::new(store, valid, kind, hz as usize, channels, mask);
            client.is_supported_exclusive_with_quirks(&wf).ok().map(|wf| (wf, out))
        })
}

/// How the endpoint is attached, from its PnP enumerator ("USB", "HDAUDIO", "BTHENUM"…).
fn transport(d: &wasapi::Device, name: &str) -> Transport {
    let enumerator = (|| -> windows::core::Result<String> {
        // SAFETY: plain COM calls on a live IMMDevice; the string is freed after copying.
        unsafe {
            let store = d.as_immdevice().OpenPropertyStore(STGM_READ)?;
            let value = store.GetValue(&PKEY_Device_EnumeratorName)?;
            let p = PropVariantToStringAlloc(&value)?;
            let s = p.to_string().unwrap_or_default();
            CoTaskMemFree(Some(p.0 as *const _));
            Ok(s)
        }
    })()
    .unwrap_or_default()
    .to_ascii_uppercase();
    let lname = name.to_lowercase();
    if enumerator.starts_with("BTH") || lname.contains("bluetooth") || lname.contains("hands-free") {
        Transport::Bluetooth
    } else if enumerator == "USB" {
        Transport::Usb
    } else if lname.contains("hdmi") || lname.contains("displayport") || lname.contains("display audio") {
        Transport::Hdmi
    } else if enumerator == "HDAUDIO" || enumerator == "INTELAUDIO" {
        Transport::BuiltIn
    } else if enumerator == "ROOT" || enumerator == "SWD" {
        Transport::Virtual
    } else {
        Transport::Other(0)
    }
}

pub fn output_devices() -> Result<Vec<DeviceInfo>> {
    com();
    let e = wasapi::DeviceEnumerator::new().map_err(wasapi_err)?;
    let list = e.get_device_collection(Direction::Render).map_err(wasapi_err)?;
    let mut out = Vec::new();
    for d in &list {
        let Ok(d) = d else { continue };
        let Ok(id) = d.get_id() else { continue };
        if let Ok(info) = (Device { id }).info() {
            out.push(info);
        }
    }
    Ok(out)
}

/// The uids of the outputs there now, and nothing more about them (see `output_watch`).
pub(crate) fn present_outputs() -> Result<Vec<String>> {
    com();
    let e = wasapi::DeviceEnumerator::new().map_err(wasapi_err)?;
    let list = e.get_device_collection(Direction::Render).map_err(wasapi_err)?;
    Ok((&list).into_iter().filter_map(|d| d.ok()?.get_id().ok()).collect())
}

/// A notice on `tx` whenever an endpoint comes, goes or changes its state (headphones in the
/// jack are an endpoint that turns active), for as long as what this answers is kept.
pub(crate) fn notify_outputs(tx: mpsc::Sender<()>) -> Result<wasapi::DeviceEventRegistration> {
    com();
    let mut on = wasapi::DeviceEventCallbacks::new();
    // (Windows calls these on a thread of its own and waits for them: they only pass it on.)
    let (state, added, removed) = (tx.clone(), tx.clone(), tx);
    on.set_device_state_callback(move |_, _| {
        let _ = state.send(());
    });
    on.set_device_added_callback(move |_| {
        let _ = added.send(());
    });
    on.set_device_removed_callback(move |_| {
        let _ = removed.send(());
    });
    let e = wasapi::DeviceEnumerator::new().map_err(wasapi_err)?;
    e.register_notification_callback(on).map_err(wasapi_err)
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
    mask: u32,
}

/// The speakers of `n` channels laid out as `mask` says (when it covers them), else the usual way.
fn speakers_for(n: usize, mask: Option<u32>) -> Vec<Speaker> {
    match mask.filter(|m| m.count_ones() as usize == n) {
        Some(m) => crate::channels::from_mask(m as u64),
        None => crate::channels::default_layout(n.max(1)),
    }
}

pub struct Player {
    device: Device,
    playback: Arc<Playback>,
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
    /// Why the stream thread stopped early (device unplugged), if it did.
    failure: Arc<Mutex<Option<UserError>>>,
    /// Since the output was given back ([`Player::release_output`]): looks out for the device in
    /// the stream thread's place.
    released: Option<Mutex<ReleasedWatch>>,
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
        let dop_ok = output::wire_dsd_rate(&track, opts).is_some_and(|r| device.supports_dop(r));
        // Shared mode can only run at the mixer's rate.
        let rates = if opts.exclusive { info.rates.clone() } else { vec![RateRange { min: info.nominal_rate, max: info.nominal_rate }] };
        // Exclusive mode opens a stereo pair, or every channel for a multichannel track on a
        // multichannel device; shared mode runs whatever the mixer has.
        let wide = opts.exclusive && track.channels > 2 && info.output_channels > 2;
        let open_channels = if wide { info.output_channels as usize } else { 2 };
        let open_mask = wide.then_some(info.channel_mask).filter(|m| m.count_ones() as usize == open_channels);
        let speakers = if opts.exclusive {
            speakers_for(open_channels, open_mask)
        } else {
            speakers_for(info.output_channels as usize, Some(info.channel_mask))
        };
        let mut plan = output::plan(&track, opts, &rates, &info.name, dop_ok, &speakers)?;

        let (fmt_tx, fmt_rx) = mpsc::sync_channel::<Result<Negotiated>>(1);
        let (pb_tx, pb_rx) = mpsc::sync_channel::<Option<Arc<Playback>>>(1);
        let stop = Arc::new(AtomicBool::new(false));
        let failure = Arc::new(Mutex::new(None));
        let thread = {
            let (id, exclusive, target, dop) = (device.id.clone(), opts.exclusive, plan.target as u32, plan.dop);
            let (channels, mask) = (open_channels, open_mask);
            let (stop, failure) = (stop.clone(), failure.clone());
            std::thread::Builder::new().name("hifi-wasapi".into()).spawn(move || {
                if let Err(e) = stream_thread(&id, exclusive, target, dop, channels, mask, &fmt_tx, &pb_rx, &stop) {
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
                return Err(e);
            }
            Err(_) => {
                let _ = thread.join();
                bail!("audio thread ended unexpectedly");
            }
        };
        if plan.dop && (!neg.format.carries_dop() || neg.format == OutFormat::F32 || (neg.rate - plan.target).abs() >= 0.5) {
            let _ = pb_tx.send(None);
            let _ = thread.join();
            return Err(output::dop_error(&info.name, (plan.target * 16.0).round() as u32));
        }
        // The device took fewer channels than asked (a driver without multichannel exclusive
        // formats): fold down to what it did take.
        if neg.channels != speakers.len() {
            match output::plan(&track, opts, &rates, &info.name, dop_ok, &speakers_for(neg.channels, Some(neg.mask))) {
                Ok(p) => plan = p,
                Err(e) => {
                    let _ = pb_tx.send(None);
                    let _ = thread.join();
                    return Err(e);
                }
            }
        }
        let path = output::signal_path(&track, opts, &plan, neg.rate, Some(neg.physical), neg.format, opts.exclusive, info.transport);
        let playback = match Playback::new(track, opts, &plan, neg.rate) {
            Ok(p) => Arc::new(p),
            Err(e) => {
                let _ = pb_tx.send(None);
                let _ = thread.join();
                return Err(e);
            }
        };
        let _ = pb_tx.send(Some(playback.clone()));
        Ok(Self { device, playback, stop, thread: Some(thread), failure, released: None, path })
    }

    pub fn device(&self) -> Device {
        self.device.clone()
    }

    /// The device went away mid-stream (unplugged, or taken by another app), or was unplugged
    /// after it was given back.
    pub fn output_error(&self) -> Option<UserError> {
        let mut failure = self.failure.lock().unwrap();
        if failure.is_none() && let Some(watch) = &self.released && watch.lock().unwrap().gone(Instant::now(), || self.device.present()) {
            *failure = Some(UserError::DeviceUnplugged);
        }
        failure.clone()
    }

    /// A long pause: end the stream, exclusive or shared, keeping the playback itself: the
    /// track, the position, paused. A paused stream runs on, on silence: in exclusive mode it
    /// keeps every other app off the device, and in either mode the PC from going to sleep. The
    /// player plays no more after this: Play has to start the track anew where it stands. True
    /// if it was released now, false for one released already, or one that failed.
    pub fn release_output(&mut self) -> bool {
        if self.released.is_some() || self.failure.lock().unwrap().is_some() {
            return false;
        }
        // (Paused already, as the caller saw it: nothing sounds, so nothing to fade.)
        self.playback.set_paused(true);
        self.end_stream();
        // (A seek a moment ago: the stream is no longer there to take it up.)
        self.playback.settle_seek();
        self.released = Some(Mutex::new(ReleasedWatch::new(Instant::now())));
        true
    }

    /// The output was given back in a long pause ([`Player::release_output`]).
    pub fn output_released(&self) -> bool {
        self.released.is_some()
    }

    /// The stream thread stops the stream and lets the device go as it ends.
    fn end_stream(&mut self) {
        self.stop.store(true, Ordering::Release);
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
    }
}

impl Drop for Player {
    fn drop(&mut self) {
        self.end_stream();
        // `playback` drops after this, joining the render thread.
    }
}

/// Open the device, negotiate the format, report it, then feed the device until `stop`.
#[allow(clippy::too_many_arguments)]
fn stream_thread(
    id: &str,
    exclusive: bool,
    target: u32,
    dop: bool,
    channels: usize,
    mask: Option<u32>,
    fmt_tx: &mpsc::SyncSender<Result<Negotiated>>,
    pb_rx: &mpsc::Receiver<Option<Arc<Playback>>>,
    stop: &AtomicBool,
) -> Result<()> {
    com();
    let device = Device { id: id.to_string() }.open()?;
    let mut client = device.get_iaudioclient().map_err(wasapi_err)?;

    let (wf, format, mode) = if exclusive {
        let (wf, format) = exclusive_format(&client, target, channels, mask, dop)
            .or_else(|| if channels != 2 { exclusive_format(&client, target, 2, None, dop) } else { None })
            .ok_or(UserError::RateRefused { khz: target as f64 / 1000.0 })?;
        let (default_period, _) = client.get_device_period().map_err(wasapi_err)?;
        let period = client.calculate_aligned_period_near(default_period, Some(128), &wf).map_err(wasapi_err)?;
        (wf, format, StreamMode::EventsExclusive { period_hns: period })
    } else {
        let mix = client.get_mixformat().map_err(wasapi_err)?;
        let format = match (mix.get_subformat(), mix.get_bitspersample(), mix.get_validbitspersample()) {
            (Ok(SampleType::Float), 32, _) => OutFormat::F32,
            (Ok(SampleType::Int), 16, _) => OutFormat::I16,
            (Ok(SampleType::Int), 24, _) => OutFormat::I24Packed,
            (Ok(SampleType::Int), 32, _) => OutFormat::I32 { bits: 32 },
            _ => bail!("unsupported Windows mixer format"),
        };
        let (default_period, _) = client.get_device_period().map_err(wasapi_err)?;
        (mix, format, StreamMode::EventsShared { autoconvert: false, buffer_duration_hns: 2 * default_period })
    };

    match client.initialize_client(&wf, Direction::Render, mode, None) {
        Ok(()) => {}
        // Exclusive mode wants a period that fits the device's buffer alignment: retry with
        // the size it suggests, as Microsoft's docs prescribe.
        Err(WasapiError::Windows(e)) if e.code() == AUDCLNT_E_BUFFER_SIZE_NOT_ALIGNED => {
            let frames = client.get_buffer_size().map_err(wasapi_err)?;
            let period = wasapi::calculate_period_100ns(frames as i64, wf.get_samplespersec() as i64);
            client = device.get_iaudioclient().map_err(wasapi_err)?;
            client
                .initialize_client(&wf, Direction::Render, StreamMode::EventsExclusive { period_hns: period }, None)
                .map_err(wasapi_err)?;
        }
        Err(e) => return Err(wasapi_err(e)),
    }
    let event = client.set_get_eventhandle().map_err(wasapi_err)?;
    let render = client.get_audiorenderclient().map_err(wasapi_err)?;
    let channels = wf.get_nchannels() as usize;
    let block = wf.get_blockalign() as usize;
    let buffer_frames = client.get_buffer_size().map_err(wasapi_err)? as usize;

    let physical = StreamFormat {
        sample_rate: wf.get_samplespersec() as f64,
        bits: wf.get_validbitspersample() as u32,
        float: matches!(wf.get_subformat(), Ok(SampleType::Float)),
        channels: channels as u32,
        non_mixable: exclusive,
    };
    let rate = wf.get_samplespersec() as f64;
    if fmt_tx.send(Ok(Negotiated { rate, format, physical, channels, mask: wf.get_dwchannelmask() })).is_err() {
        return Ok(());
    }
    let Ok(Some(playback)) = pb_rx.recv() else { return Ok(()) };

    // Pro Audio scheduling class: the thread wakes on time even under load.
    // SAFETY: plain Win32 call; the handle is released when the thread ends.
    let _mmcss = unsafe { AvSetMmThreadCharacteristicsW(w!("Pro Audio"), &mut 0) };

    let mut scratch = vec![0u8; buffer_frames.max(1) * block];
    let mut write = |frames: usize| -> Result<()> {
        if frames == 0 {
            return Ok(());
        }
        let data = &mut scratch[..frames * block];
        playback.shared().render(&mut [OutBuf { data: &mut *data, channels, format }]);
        render.write_to_device(data, None).map_err(wasapi_err)
    };

    // Fill the whole buffer before starting, so playback opens on audio, not on silence.
    write(client.get_available_space_in_frames().map_err(wasapi_err)? as usize)?;
    client.start_stream().map_err(wasapi_err)?;
    let mut timeouts = 0;
    let result = loop {
        if stop.load(Ordering::Acquire) {
            break Ok(());
        }
        if event.wait_for_event(200).is_err() {
            // No buffer request for 200 ms: the device is gone (or the system is stalling).
            timeouts += 1;
            if timeouts >= 10 {
                break Err(UserError::DeviceStalled.into());
            }
            continue;
        }
        timeouts = 0;
        let frames = match client.get_available_space_in_frames() {
            Ok(f) => f as usize,
            Err(e) => break Err(wasapi_err(e)).context(UserError::DeviceUnplugged),
        };
        if let Err(e) = write(frames.min(buffer_frames)) {
            break Err(e).context(UserError::DeviceUnplugged);
        }
    };
    let _ = client.stop_stream();
    result
}
