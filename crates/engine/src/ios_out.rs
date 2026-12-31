//! iPhone / iPad output: AVAudioSession picks the hardware rate, a RemoteIO audio unit pulls
//! the samples.
//!
//! iOS has one output route at a time (speaker, headphones, a USB DAC, Bluetooth…) and no
//! hog mode. What it does have:
//! - **The playback category without mixing**: other apps go quiet while we play, so nothing
//!   else is summed into our stream.
//! - **A preferred sample rate**: on a USB DAC iOS runs the DAC at the rate we ask for (when
//!   the DAC has it). We ask for the track's rate, read back what we got, and resample
//!   ourselves only if the answer differs.
//!
//! iOS's own pipeline is 32-bit float, which holds any 24-bit sample exactly. The one thing
//! that can still touch the samples is the system volume: below maximum, iOS scales them on the
//! speaker and other ports without a volume of their own. A wired DAC is different: iOS sends
//! the volume to the DAC's own control, or, for a DAC without one (the FiiO Q7), locks the
//! volume and sends full scale, while `outputVolume` keeps reporting the old slider position.
//! [`system_volume`] therefore reports the volume only where iOS may scale with it, and the UI
//! says so. DoP — where any scaling turns DSD into loud noise — still asks for the slider at
//! maximum on every route (that reading can't prove a DAC route unscaled), with a watchdog that
//! mutes within milliseconds if the volume moves or the route changes.

use std::collections::HashMap;
use std::ffi::c_void;
use std::ops::Deref;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::thread::JoinHandle;
use std::time::Duration;

use anyhow::{Result, anyhow, bail};
use coreaudio_sys as ca;
use objc2::rc::Retained;
use objc2_avf_audio::{
    AVAudioSession, AVAudioSessionCategoryPlayback, AVAudioSessionPortAirPlay, AVAudioSessionPortBluetoothA2DP,
    AVAudioSessionPortBluetoothHFP, AVAudioSessionPortBluetoothLE, AVAudioSessionPortBuiltInSpeaker,
    AVAudioSessionPortCarAudio, AVAudioSessionPortHDMI, AVAudioSessionPortHeadphones,
    AVAudioSessionPortUSBAudio,
};
use objc2_foundation::NSString;

use crate::UserError;
use crate::decode::Track;
use crate::output::{self, OutBuf, OutFormat, PlayOptions, Playback, SignalPath, StreamFormat, Transport};
use crate::rate::RateRange;

/// The common rates of both families, up to what iOS takes from a USB DAC: what a wired
/// output is asked for when the track's own rate isn't the target (upsampling, DSD output).
const USB_RATES: [f64; 8] = [44_100.0, 48_000.0, 88_200.0, 96_000.0, 176_400.0, 192_000.0, 352_800.0, 384_000.0];
/// Highest device rate we try DoP at (DSD256 → 352.8 kHz).
const MAX_DOP_RATE: u32 = 384_000;
/// Volume counts as "full" from here (the slider's float is not always exactly 1).
const FULL_VOLUME: f32 = 0.999;

fn session() -> Retained<AVAudioSession> {
    // SAFETY: the shared session is a process-wide singleton, safe from any thread.
    unsafe { AVAudioSession::sharedInstance() }
}

/// Playback category, no mixing with other apps. Set once; repeating it is harmless.
fn configure() -> Result<()> {
    let s = session();
    // SAFETY: plain property calls on the shared session; the category is a framework static.
    unsafe {
        let cat = AVAudioSessionCategoryPlayback.ok_or_else(|| anyhow!("AVAudioSession unavailable"))?;
        s.setCategory_error(cat).map_err(|e| UserError::AudioSetup { detail: e.to_string() })?;
    }
    Ok(())
}

/// The volume slider's position (0…1), whatever the route does with it.
fn slider_volume() -> f32 {
    // SAFETY: plain property read.
    unsafe { session().outputVolume() }
}

/// The system volume (0…1) where iOS may scale the samples with it. None on a wired output:
/// there the volume goes to the DAC's own control, or is locked with the samples at full scale.
pub fn system_volume() -> Option<f32> {
    (!current_route().is_some_and(|r| r.wired)).then(slider_volume)
}

/// The slider's position on a wired output, where [`system_volume`] reports nothing. Only for
/// the UI's reminder: a DAC whose volume the iPhone's keys move may get scaled samples below
/// maximum, while one without a volume of its own (iOS locks the keys) gets them untouched,
/// and the two can't be told apart here.
pub fn wired_slider_volume() -> Option<f32> {
    current_route().is_some_and(|r| r.wired).then(slider_volume)
}

/// Why DSD can't go out as DoP right now, if something system-wide prevents it.
pub fn dop_blocker() -> Option<UserError> {
    (slider_volume() < FULL_VOLUME).then_some(UserError::DopVolume)
}

struct Route {
    uid: String,
    name: String,
    transport: Transport,
    channels: u32,
    /// A wired digital output (USB DAC, adapter, line out, HDMI): worth asking for any rate.
    wired: bool,
}

fn is_port(port: &NSString, known: Option<&NSString>) -> bool {
    known.is_some_and(|k| k == port)
}

fn current_route() -> Option<Route> {
    let s = session();
    // SAFETY: plain property reads; the port-type constants are framework statics.
    unsafe {
        let route = s.currentRoute();
        let outputs = route.outputs();
        let port = outputs.firstObject()?;
        let kind = port.portType();
        let speaker = is_port(&kind, AVAudioSessionPortBuiltInSpeaker);
        let transport = if is_port(&kind, AVAudioSessionPortUSBAudio) {
            Transport::Usb
        } else if is_port(&kind, AVAudioSessionPortBluetoothA2DP)
            || is_port(&kind, AVAudioSessionPortBluetoothLE)
            || is_port(&kind, AVAudioSessionPortBluetoothHFP)
        {
            Transport::Bluetooth
        } else if is_port(&kind, AVAudioSessionPortAirPlay) {
            Transport::AirPlay
        } else if is_port(&kind, AVAudioSessionPortHDMI) {
            Transport::Hdmi
        } else if speaker || is_port(&kind, AVAudioSessionPortHeadphones) {
            Transport::BuiltIn
        } else {
            // Line out, car audio, and port types iOS adds later.
            Transport::Other(0)
        };
        let car = is_port(&kind, AVAudioSessionPortCarAudio);
        Some(Route {
            uid: port.UID().to_string(),
            name: if speaker { "Speaker".into() } else { port.portName().to_string() },
            transport,
            channels: (s.outputNumberOfChannels().max(1) as u32).max(port.channels().map_or(0, |c| c.count() as u32)),
            // iOS names a USB DAC's port after the jack the DAC declares (the FiiO Q7 comes up
            // as Headphones, others as line out), so every wired port gets the full rate list.
            wired: !speaker && !car && transport.can_be_bit_perfect(),
        })
    }
}

/// Rates we have seen a route actually run at, by route UID. iOS can't list a DAC's rates
/// without switching to each of them, so we learn them as we play.
fn seen_rates() -> &'static Mutex<HashMap<String, Vec<f64>>> {
    static SEEN: OnceLock<Mutex<HashMap<String, Vec<f64>>>> = OnceLock::new();
    SEEN.get_or_init(Default::default)
}

/// DoP rates a route turned out not to take (asked for, got something else).
fn failed_dop() -> &'static Mutex<HashMap<String, Vec<u32>>> {
    static FAILED: OnceLock<Mutex<HashMap<String, Vec<u32>>>> = OnceLock::new();
    FAILED.get_or_init(Default::default)
}

fn remember_rate(uid: &str, hz: f64) {
    let mut g = seen_rates().lock().unwrap();
    let v = g.entry(uid.to_string()).or_default();
    if !v.iter().any(|r| (r - hz).abs() < 0.5) {
        v.push(hz);
        v.sort_by(f64::total_cmp);
    }
}

#[derive(Debug, Clone)]
pub struct DeviceInfo {
    pub device: Device,
    pub name: String,
    pub uid: String,
    pub transport: Transport,
    pub output_channels: u32,
    /// The rate the route runs at now.
    pub nominal_rate: f64,
    /// Rates the route has run at (plus the current one).
    pub rates: Vec<RateRange>,
    pub is_default: bool,
    /// See [`Route::wired`].
    pub wired: bool,
}

/// The current output route, by its port UID.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Device {
    pub uid: String,
}

impl Device {
    pub fn default_output() -> Result<Self> {
        let r = current_route().ok_or(UserError::NoDevice)?;
        Ok(Self { uid: r.uid })
    }

    pub fn info(&self) -> Result<DeviceInfo> {
        let r = current_route().filter(|r| r.uid == self.uid).ok_or(UserError::DeviceNotFound)?;
        // SAFETY: plain property read.
        let now = unsafe { session().sampleRate() };
        remember_rate(&r.uid, now);
        let rates = seen_rates().lock().unwrap().get(&r.uid).cloned().unwrap_or_default();
        Ok(DeviceInfo {
            device: self.clone(),
            uid: r.uid,
            name: r.name,
            transport: r.transport,
            output_channels: r.channels,
            nominal_rate: now,
            rates: rates.into_iter().map(RateRange::exact).collect(),
            is_default: true,
            wired: r.wired,
        })
    }

    /// DoP needs a USB DAC that runs at `dsd_rate / 16`. iOS can't be asked in advance, so a
    /// USB route is assumed able until a start proves otherwise.
    pub fn supports_dop(&self, dsd_rate: u32) -> bool {
        let dev_rate = dsd_rate / 16;
        current_route().is_some_and(|r| r.uid == self.uid && r.transport == Transport::Usb)
            && dev_rate <= MAX_DOP_RATE
            && !failed_dop().lock().unwrap().get(&self.uid).is_some_and(|v| v.contains(&dev_rate))
    }
}

pub fn output_devices() -> Result<Vec<DeviceInfo>> {
    let _ = configure();
    Ok(Device::default_output().and_then(|d| d.info()).into_iter().collect())
}

// ---------------------------------------------------------------------------------------------
// Playback
// ---------------------------------------------------------------------------------------------

/// What the render callback gets as its user data.
struct IoContext {
    playback: Playback,
    /// Write silence instead of audio (route changed, or volume moved during DoP).
    mute: AtomicBool,
}

pub struct Player {
    device: Device,
    /// None once the output was given back ([`Player::release_output`]).
    unit: Option<ca::AudioUnit>,
    /// Boxed: the callback holds its address.
    io: Box<IoContext>,
    stop: Arc<AtomicBool>,
    /// The output was given back during a long pause: the watchdog only looks out for a new route.
    released: Arc<AtomicBool>,
    watchdog: Option<JoinHandle<()>>,
    failure: Arc<Mutex<Option<UserError>>>,
    pub path: SignalPath,
}

// SAFETY: the AudioUnit handle is only used from `start`, `release_output` and `drop` (the last
// two with the player to themselves); the callback reaches `io` through its own pointer.
unsafe impl Send for Player {}
unsafe impl Sync for Player {}

impl Deref for Player {
    type Target = Playback;
    fn deref(&self) -> &Playback {
        &self.io.playback
    }
}

fn check(status: ca::OSStatus, what: &str) -> Result<()> {
    if status == 0 { Ok(()) } else { bail!("{what}: OSStatus {status}") }
}

/// Ask iOS for `hz`, bring the session up, and return the rate the hardware actually runs at.
fn activate_at(hz: f64) -> Result<f64> {
    configure()?;
    let s = session();
    // SAFETY: plain property calls on the shared session.
    unsafe {
        if let Err(e) = s.setPreferredSampleRate_error(hz) {
            log::warn!("preferred rate {hz}: {e}");
        }
        // ~20 ms buffers: low enough for snappy seeks, long enough to survive a busy UI.
        let _ = s.setPreferredIOBufferDuration_error(0.02);
        s.setActive_error(true).map_err(|e| {
            log::warn!("setActive: {e}");
            UserError::AudioBusy
        })?;
        Ok(s.sampleRate())
    }
}

impl Player {
    pub fn start(device: Device, track: Arc<Track>, opts: &PlayOptions) -> Result<Self> {
        let info = device.info()?;
        let dop_ok = output::wire_dsd_rate(&track, opts).is_some_and(|r| device.supports_dop(r)) && dop_blocker().is_none();
        // iOS can't list a route's rates, so on a wired output ask for the file's own rate (or
        // the upsampling target) and read back what iOS took: a refused rate is resampled to
        // below. The speaker, Bluetooth and AirPlay keep the rates they have been seen at.
        let layout = crate::channels::default_layout(2);
        // Only rates the resampler can reach from this track (an odd source rate can't go to
        // every one); the track's own rate always.
        let src = track.sample_rate;
        let feasible = |hz: &f64| {
            let r = hz.round() as u32;
            r == src || crate::dsp::resample::phases(src, r) <= crate::dsp::resample::MAX_PHASES
        };
        let seen: Vec<RateRange> = info.rates.into_iter().filter(|r| feasible(&r.min)).collect();
        let mut rates = seen.clone();
        if info.wired {
            rates.extend(USB_RATES.into_iter().chain([f64::from(src)]).filter(feasible).map(RateRange::exact));
        }
        let mut plan = match output::plan(&track, opts, &rates, &info.name, dop_ok, &layout) {
            Ok(plan) => plan,
            // A guessed rate can ask the resampler for more than it does (an odd source rate
            // upsampled to 192 kHz): then plan among the rates the route is known to run at, as
            // before the guesses.
            Err(e) if info.wired => output::plan(&track, opts, &seen, &info.name, dop_ok, &layout).map_err(|_| e)?,
            Err(e) => return Err(e),
        };
        let mut device_rate = activate_at(plan.target)?;
        remember_rate(&info.uid, device_rate);
        if (device_rate - plan.target).abs() >= 0.5 {
            if plan.dop {
                failed_dop().lock().unwrap().entry(info.uid.clone()).or_default().push(plan.target as u32);
                return Err(output::dop_error(&info.name, (plan.target * 16.0).round() as u32));
            }
            // iOS kept another rate: plan again among the rates this route is known to take (the
            // one it kept among them), so a refused 768 kHz still gets 384 kHz if that was seen
            // here, and ask once more when that is another rate.
            // (Not the rate just refused: the one retry tries another.)
            let refused = plan.target;
            let known: Vec<RateRange> = seen_rates().lock().unwrap().get(&info.uid).cloned().unwrap_or_default().into_iter()
                .filter(|hz| (hz - refused).abs() >= 0.5 && feasible(hz))
                .map(RateRange::exact)
                .collect();
            if let Ok(retry) = output::plan(&track, opts, &known, &info.name, false, &layout) {
                if (retry.target - device_rate).abs() >= 0.5 {
                    device_rate = activate_at(retry.target)?;
                    remember_rate(&info.uid, device_rate);
                }
                if (retry.target - device_rate).abs() < 0.5 {
                    plan = retry;
                }
            }
            if (plan.target - device_rate).abs() >= 0.5 {
                plan = output::plan(&track, opts, &[RateRange::exact(device_rate)], &info.name, false, &layout)?;
            }
        }

        let channels = 2u32;
        let physical = StreamFormat { sample_rate: device_rate, bits: 32, float: true, channels, non_mixable: false };
        let path = output::signal_path(&track, opts, &plan, device_rate, Some(physical), OutFormat::F32, opts.exclusive, info.transport);
        let playback = Playback::new(track, opts, &plan, device_rate)?;
        let io = Box::new(IoContext { playback, mute: AtomicBool::new(false) });
        let unit = open_unit(&io, device_rate, channels)?;

        let stop = Arc::new(AtomicBool::new(false));
        let released = Arc::new(AtomicBool::new(false));
        let failure = Arc::new(Mutex::new(None));
        let watchdog = {
            let (stop, released, failure) = (stop.clone(), released.clone(), failure.clone());
            let (uid, dop) = (info.uid.clone(), plan.dop);
            let io_addr = &*io as *const IoContext as usize;
            std::thread::Builder::new()
                .name("hifi-route".into())
                .spawn(move || {
                    // SAFETY: `io` is boxed and outlives this thread: Player::drop joins it
                    // before the box is freed.
                    let io = unsafe { &*(io_addr as *const IoContext) };
                    watch(io, &uid, dop, &stop, &released, &failure);
                })
                .ok()
        };
        Ok(Self { device, unit: Some(unit), io, stop, released, watchdog, failure, path })
    }

    pub fn device(&self) -> Device {
        self.device.clone()
    }

    /// The route changed under us (DAC unplugged, headphones pulled) — playback is paused —
    /// or, during DoP, the volume is below maximum (muted until it is back).
    pub fn output_error(&self) -> Option<UserError> {
        self.failure.lock().unwrap().clone()
    }

    /// A pause of more than a moment: stop the output, keeping the playback itself (the track,
    /// the position, paused). While the unit runs, even on silence, iOS takes the app for one
    /// that plays: it never sleeps, screen off or not, and drains the battery for as long as the
    /// pause lasts, and the lock screen offers Pause where Play belongs.
    /// Without it iOS puts the app to sleep a moment after it leaves the screen, and wakes it
    /// for Play on the lock screen. (The session stays active, as after the queue's end: iOS
    /// takes it back itself when the app sleeps. The simulator never puts an app to sleep once
    /// it has played, whatever it gives back: this shows on a device only.) The player plays no
    /// more after this: Play has to start the track anew where it stands. True if it was
    /// released now, false for one released already.
    pub fn release_output(&mut self) -> bool {
        if self.unit.is_none() {
            return false;
        }
        // (Paused already, as the caller saw it: nothing sounds, so nothing to fade.)
        self.io.playback.set_paused(true);
        self.released.store(true, Ordering::Release);
        self.close_unit();
        // (A seek a moment ago, or one while muted: no callback is left to take it up.)
        self.io.playback.settle_seek();
        true
    }

    /// The output was given back in a long pause ([`Player::release_output`]).
    pub fn output_released(&self) -> bool {
        self.unit.is_none()
    }

    fn close_unit(&mut self) {
        let Some(unit) = self.unit.take() else { return };
        // SAFETY: the unit came from `open_unit`; after Stop the callback no longer runs.
        unsafe {
            ca::AudioOutputUnitStop(unit);
            ca::AudioUnitUninitialize(unit);
            ca::AudioComponentInstanceDispose(unit);
        }
    }
}

/// How often the watchdog looks at the route once the output was given back.
const RELEASED_LOOK: Duration = Duration::from_millis(500);

/// Watch the output while we play:
/// - The route changed (DAC unplugged, headphones pulled): pause — Apple's rule, and the UI
///   restarts the track on the new route, paused. DoP is also muted at once, so the new route
///   never gets a burst of DoP-as-PCM noise.
/// - DoP and the volume left maximum: iOS would scale the DoP words into noise, so mute until
///   it is back at maximum.
///
/// Polls: fast enough during DoP that a scaled stream never reaches the ear for more than a few ms.
///
/// Once the output was given back in a long pause (`released`) nothing sounds: it looks now and
/// then, so that the UI still hears of the route it was on being gone. Only at the second look
/// in a row, though: woken by Play on the lock screen with the route changed meanwhile, the app
/// starts the track anew on the new one, and this player goes; the UI, told first, would load
/// the track there paused.
fn watch(io: &IoContext, uid: &str, dop: bool, stop: &AtomicBool, released: &AtomicBool, failure: &Mutex<Option<UserError>>) {
    let every = Duration::from_millis(if dop { 5 } else { 40 });
    let mut seen_gone = false;
    while !stop.load(Ordering::Acquire) {
        let idle = released.load(Ordering::Acquire);
        let gone = current_route().is_none_or(|r| r.uid != uid);
        if gone && idle && !seen_gone {
            seen_gone = true;
            std::thread::park_timeout(RELEASED_LOOK);
            continue;
        }
        seen_gone = false;
        if gone {
            if dop {
                io.mute.store(true, Ordering::Release);
            }
            io.playback.set_paused(true);
            *failure.lock().unwrap() = Some(UserError::DeviceUnplugged);
            return;
        }
        if idle {
            // Nothing goes out as DoP any more: a volume below maximum is no news until Play.
            failure.lock().unwrap().take_if(|e| matches!(e, UserError::DopVolume));
        } else if dop {
            let low = slider_volume() < FULL_VOLUME;
            if low != io.mute.load(Ordering::Acquire) {
                io.mute.store(low, Ordering::Release);
                *failure.lock().unwrap() = low.then_some(UserError::DopVolume);
            }
        }
        // (Parked, not asleep: `drop` doesn't wait for the next look.)
        std::thread::park_timeout(if idle { RELEASED_LOOK } else { every });
    }
}

fn open_unit(io: &IoContext, rate: f64, channels: u32) -> Result<ca::AudioUnit> {
    let desc = ca::AudioComponentDescription {
        componentType: ca::kAudioUnitType_Output,
        componentSubType: ca::kAudioUnitSubType_RemoteIO,
        componentManufacturer: ca::kAudioUnitManufacturer_Apple,
        componentFlags: 0,
        componentFlagsMask: 0,
    };
    let bytes = 4 * channels;
    let asbd = ca::AudioStreamBasicDescription {
        mSampleRate: rate,
        mFormatID: ca::kAudioFormatLinearPCM,
        mFormatFlags: ca::kAudioFormatFlagIsFloat | ca::kAudioFormatFlagIsPacked,
        mBytesPerPacket: bytes,
        mFramesPerPacket: 1,
        mBytesPerFrame: bytes,
        mChannelsPerFrame: channels,
        mBitsPerChannel: 32,
        mReserved: 0,
    };
    // Apple's figure for playback with the screen locked, when iOS stretches the buffers.
    let max_frames: u32 = 4096;
    let callback = ca::AURenderCallbackStruct {
        inputProc: Some(render_cb),
        inputProcRefCon: io as *const IoContext as *mut c_void,
    };
    // SAFETY: standard RemoteIO setup. The refcon points at the boxed `IoContext`, which
    // outlives the unit (Player::drop disposes of the unit first).
    unsafe {
        let comp = ca::AudioComponentFindNext(std::ptr::null_mut(), &desc);
        if comp.is_null() {
            bail!("RemoteIO unavailable");
        }
        let mut unit: ca::AudioUnit = std::ptr::null_mut();
        check(ca::AudioComponentInstanceNew(comp, &mut unit), "open RemoteIO")?;
        let set = |prop: u32, scope: u32, data: *const c_void, size: usize| {
            check(ca::AudioUnitSetProperty(unit, prop, scope, 0, data, size as u32), "configure RemoteIO")
        };
        let result = (|| {
            set(
                ca::kAudioUnitProperty_StreamFormat,
                ca::kAudioUnitScope_Input,
                &asbd as *const _ as *const c_void,
                size_of_val(&asbd),
            )?;
            set(
                ca::kAudioUnitProperty_MaximumFramesPerSlice,
                ca::kAudioUnitScope_Global,
                &max_frames as *const _ as *const c_void,
                size_of_val(&max_frames),
            )?;
            set(
                ca::kAudioUnitProperty_SetRenderCallback,
                ca::kAudioUnitScope_Input,
                &callback as *const _ as *const c_void,
                size_of_val(&callback),
            )?;
            check(ca::AudioUnitInitialize(unit), "initialize RemoteIO")?;
            check(ca::AudioOutputUnitStart(unit), "start RemoteIO")
        })();
        if let Err(e) = result {
            ca::AudioComponentInstanceDispose(unit);
            return Err(e);
        }
        Ok(unit)
    }
}

impl Drop for Player {
    fn drop(&mut self) {
        self.close_unit();
        self.stop.store(true, Ordering::Release);
        if let Some(t) = self.watchdog.take() {
            t.thread().unpark();
            let _ = t.join();
        }
        // Then `io` drops, joining the render thread. The session stays active, so the next
        // track starts without iOS re-routing.
    }
}

/// The realtime callback: no locks, no allocation, nothing of unbounded duration.
unsafe extern "C" fn render_cb(
    refcon: *mut c_void,
    _flags: *mut ca::AudioUnitRenderActionFlags,
    _time: *const ca::AudioTimeStamp,
    _bus: u32,
    _frames: u32,
    data: *mut ca::AudioBufferList,
) -> ca::OSStatus {
    // SAFETY: `refcon` is the `IoContext` set in `open_unit`, alive while the unit runs;
    // `data` is a valid interleaved buffer list for this call.
    let (io, buffers) = unsafe {
        let list = &mut *data;
        (&*(refcon as *const IoContext), std::slice::from_raw_parts_mut(list.mBuffers.as_mut_ptr(), list.mNumberBuffers as usize))
    };
    let Some(b) = buffers.first_mut() else { return 0 };
    if b.mData.is_null() {
        return 0;
    }
    // SAFETY: see above.
    let bytes = unsafe { std::slice::from_raw_parts_mut(b.mData as *mut u8, b.mDataByteSize as usize) };
    if io.mute.load(Ordering::Acquire) {
        bytes.fill(0);
        return 0;
    }
    io.playback.shared().render(&mut [OutBuf { data: bytes, channels: b.mNumberChannels as usize, format: OutFormat::F32 }]);
    0
}
