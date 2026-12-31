//! A USB DAC driven over usbfs: taking it from the kernel's driver, asking its rates, setting
//! it up for a track, and the thread that streams to it.
//!
//! Everything here talks to the device through [`Transport`], which [`super::Usbfs`] implements
//! on the real file descriptor and the tests implement with a fake device, so the whole start
//! sequence and the streaming loop run in the tests on any host.
//!
//! Lifecycle: [`UsbDac::open`] takes the audio interfaces from snd-usb-audio (Android loses the
//! DAC as a sound device until the `UsbDac` and its last stream are dropped, which gives it
//! back). [`UsbDac::start`] sets the rate and the alt setting and starts a [`UsbStream`];
//! dropping the stream stops it and puts the interface back to alt 0. One stream at a time;
//! a rate change is a new stream on the same `UsbDac`. [`UsbDac::start_native`] does the same
//! for native DSD on a raw alt; such a stream idles in DSD silence and plays a short lead-out
//! of it before it stops.

use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock, mpsc};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use super::dsd::{DsdLayout, DsdRate, ModeSwitch, NativeSpec, RawRates};
use super::pack::{choose_raw_alt, feedback_mode, only_implicit_feedback, out_format_for, playable};
use super::raised::Keeper;
use super::requests::{self, ControlRequest, Data, FreqRange, uac1, uac2};
use super::usbfs::{IsoUrb, Urb, errno};
use super::{
    Access, AltRates, AudioFunction, ClockKind, ClockNode, ClockSource, Feedback, FeedbackDecoder, FormatKind, Pacer,
    StreamAlt, UacVersion, UsbAudioDevice, UsbAudioError, UsbSpeed, Want, choose_alt, parse,
};
use crate::output::OutFormat;

/// Control transfers time out after this (a class request answers in far less).
const CONTROL_TIMEOUT_MS: u32 = 1000;
/// Audio per OUT URB. See [`ring_plan`] for the numbers.
const URB_US: u32 = 2000;
/// OUT URBs kept in flight when a stream starts.
const OUT_URBS: usize = 6;
/// OUT URBs a stream may grow to after underruns (see [`run`]): 24 ms queued.
const MAX_OUT_URBS: usize = 12;
/// OUT URBs added at each growth.
const GROW_BY: usize = 2;
/// A native DSD stream starts with this many (32 ms) and may grow to `NATIVE_MAX_OUT_URBS`
/// (64 ms). What feeds it is often the PCM-to-DSD encoder, the heaviest work the app does,
/// whose threads held the streaming thread off for up to 22.5 ms at DSD128 on a Snapdragon
/// 7s Gen 3 before it had a hint session of its own (see perf_hint.rs `StreamingHint`); a
/// scheduler that still does is met with a deeper queue from the start. Nothing waits on
/// these few ms: a DSD stream has no volume to follow.
const NATIVE_OUT_URBS: usize = 16;
const NATIVE_MAX_OUT_URBS: usize = 32;
/// A reap this many URBs short of the queue running dry is close enough to grow it (see
/// [`stream`]): on the same phone, with 24 ms queued, gaps of 20–22.5 ms and no gap
/// longer still clicked now and then.
const CLOSE_URBS: usize = 2;
/// Time a native stream's lead-out may take beyond the audio it has to play out.
const DRAIN_SLACK: Duration = Duration::from_millis(250);
/// Silence sent ahead of the music when the DAC has to lock to a new rate or format: many
/// DACs mute for a moment then (the clock locking, relays) and would swallow the start of the
/// track.
const LEAD_IN_MS: u32 = 300;
/// Feedback URBs kept in flight.
const FEEDBACK_URBS: usize = 2;
/// Reads of a just-set rate before giving up on it, `SETTLE_MS` apart: some DACs answer the
/// old rate for a moment.
const RATE_TRIES: u32 = 10;
/// Reads of a clock's validity after a rate change: a PLL takes a while to lock.
const VALID_TRIES: u32 = 25;
const SETTLE_MS: u32 = 20;
/// Longest wait for a URB in the streaming loop before checking for stop again.
const POLL_MS: u32 = 50;
/// No URB back for this long while streaming: the device or the host controller stopped.
const STALL: Duration = Duration::from_secs(1);
/// URBs failing in a row for this long: give up.
const BAD_URBS: u32 = 1_000_000 / URB_US;
/// Endpoint stalls in a row before giving up (each one is cleared and retried).
const MAX_PIPE_STALLS: u32 = 3;
/// Stop waits this long for discarded URBs to come back; what doesn't is leaked, not freed.
const DRAIN: Duration = Duration::from_secs(1);
/// Subranges asked for in a RANGE request at most (the answer must fit a page for usbfs).
const MAX_SUBRANGES: u16 = 64;

// ---------------------------------------------------------------------------------------------
// The transport
// ---------------------------------------------------------------------------------------------

/// What the DAC code needs from usbfs. Errors are [`UsbAudioError::DeviceGone`] when the
/// device is no longer there, [`UsbAudioError::Busy`] for an interface another program holds,
/// and [`UsbAudioError::Io`] with the errno otherwise (EPIPE: the device stalled the request).
pub trait Transport: Send + Sync + 'static {
    /// One control transfer on endpoint 0: `data` receives a device-to-host answer (and is at
    /// least `wLength` long); a host-to-device request sends `req.out_bytes()`. Returns the
    /// bytes received.
    fn control(&self, req: &ControlRequest, data: &mut [u8], timeout_ms: u32) -> Result<usize, UsbAudioError>;
    /// Unbind the kernel's driver from `interface` and claim it.
    fn claim_interface(&self, interface: u8) -> Result<(), UsbAudioError>;
    fn release_interface(&self, interface: u8) -> Result<(), UsbAudioError>;
    /// Let the kernel's drivers bind to `interface` again.
    fn attach_kernel_driver(&self, interface: u8) -> Result<(), UsbAudioError>;
    /// The driver bound to `interface` now ("snd-usb-audio", or "usbfs" for a program's
    /// claim), or None when none is.
    fn kernel_driver(&self, interface: u8) -> Result<Option<String>, UsbAudioError>;
    fn set_interface(&self, interface: u8, alt_setting: u8) -> Result<(), UsbAudioError>;
    fn clear_halt(&self, endpoint: u8) -> Result<(), UsbAudioError>;
    /// Reset the device on the bus: it comes back as it powers on, with the same address.
    /// Only for a DAC a vendor request may have left in a mode the system can't play.
    fn reset_device(&self) -> Result<(), UsbAudioError>;
    /// Hand a URB to the device.
    ///
    /// # Safety
    /// `urb` must be a URB header followed by its packet descriptors and pointing at its
    /// buffer (an [`IsoUrb`]), all of which stay valid and unmoved until [`Transport::reap_urb`]
    /// returns it (or the transport is dropped).
    unsafe fn submit_urb(&self, urb: *mut Urb) -> Result<(), UsbAudioError>;
    /// Ask for a submitted URB to be cancelled; it still has to be reaped. Only the address is
    /// used, so this is safe with any value.
    fn discard_urb(&self, urb: *mut Urb);
    /// The next completed URB, waiting up to `timeout_ms`; None if none came. Completed URBs
    /// stay reapable after the device is gone; [`UsbAudioError::DeviceGone`] means none is
    /// left (for now).
    fn reap_urb(&self, timeout_ms: u32) -> Result<Option<*mut Urb>, UsbAudioError>;
    /// Wait for the device to settle (a fake device doesn't need to).
    fn settle(&self, ms: u32) {
        std::thread::sleep(Duration::from_millis(u64::from(ms)));
    }
    /// The time, for timing reaps (a fake device keeps its own clock, so a test doesn't hang
    /// on how busy the machine is).
    fn now(&self) -> Instant {
        Instant::now()
    }
}

// ---------------------------------------------------------------------------------------------
// What the descriptors alone answer (no file descriptor needed)
// ---------------------------------------------------------------------------------------------

/// The alt settings we play: stereo linear PCM, except those that need implicit feedback.
fn stereo_pcm(alts: &[StreamAlt]) -> impl Iterator<Item = &StreamAlt> {
    alts.iter().filter(|a| a.format == FormatKind::Pcm && a.channels == 2 && playable(a))
}

/// The function to play through: the first in the active configuration (as the kernel set
/// it), else the first one at all.
pub fn pick_function(device: &UsbAudioDevice, active_configuration: Option<u8>) -> Option<&AudioFunction> {
    device
        .functions
        .iter()
        .find(|f| Some(f.configuration) == active_configuration)
        .or_else(|| device.functions.first())
}

/// Every audio-class interface (AudioControl, AudioStreaming, MIDI) of a configuration, in
/// descriptor order. snd-usb-audio binds them all; it only binds again cleanly once it has
/// let go of every one, so we take them all.
pub fn audio_interfaces(raw: &[u8], configuration: u8) -> Vec<u8> {
    let mut out = Vec::new();
    let mut current = None;
    let mut pos = 0;
    while let Some(&len) = raw.get(pos) {
        let len = usize::from(len);
        let Some(d) = raw.get(pos..pos + len).filter(|_| len >= 2) else { break };
        pos += len;
        match d[1] {
            0x02 if d.len() >= 6 => current = Some(d[5]),
            0x04 if d.len() >= 9 && current == Some(configuration) && d[5] == 0x01 && !out.contains(&d[2]) => out.push(d[2]),
            _ => {}
        }
    }
    out
}

/// The bus speed when the kernel can't say (`USBDEVFS_GET_SPEED` came with Linux 4.14, which
/// some Android 9 phones don't have), read from what the function's endpoints only make
/// sense at:
///
/// - a feedback endpoint of 4 bytes or more carries 16.16 per microframe: high speed; one of
///   exactly 3 bytes carries 10.14 per frame: full speed (USB 2.0 §5.12.4.2);
/// - a data endpoint of more than 1023 bytes per interval exists only at high speed
///   (1023 is the full-speed isochronous maximum);
/// - a data endpoint polled less often than every service interval (bInterval above 1):
///   full-speed audio endpoints are polled every frame.
///
/// Otherwise the class decides: USB Audio 2.0 DACs run at high speed (the class was made for
/// it), 1.0 ones nearly always at full speed.
pub fn guess_speed(function: &AudioFunction) -> UsbSpeed {
    let alts = &function.streams;
    let feedback = || alts.iter().filter_map(|a| a.feedback);
    if feedback().any(|f| f.max_packet_bytes >= 4) {
        UsbSpeed::High
    } else if feedback().any(|f| f.max_packet_bytes == 3) {
        UsbSpeed::Full
    } else if alts.iter().any(|a| a.endpoint.max_packet_bytes > 1023 || a.endpoint.interval > 1) {
        UsbSpeed::High
    } else {
        match function.uac {
            UacVersion::Uac2 => UsbSpeed::High,
            UacVersion::Uac1 => UsbSpeed::Full,
        }
    }
}

/// The highest rate an alt's packets carry.
fn max_rate(alt: &StreamAlt, speed: UsbSpeed) -> u32 {
    if !(1..=16).contains(&alt.endpoint.interval) {
        return 0;
    }
    let per_second = u64::from(alt.max_frames_per_packet()) * u64::from(speed.frames_per_second());
    (per_second >> (alt.endpoint.interval - 1)).min(u64::from(u32::MAX)) as u32
}

/// `ranges` cut down to what the stereo PCM alts among `alts` can carry: whatever is above
/// the most any packet holds goes.
pub fn fit_ranges(ranges: &[FreqRange], alts: &[StreamAlt], speed: UsbSpeed) -> Vec<FreqRange> {
    let top = stereo_pcm(alts).map(|a| max_rate(a, speed)).max().unwrap_or(0);
    let mut out: Vec<FreqRange> = ranges
        .iter()
        .filter(|r| r.min > 0 && r.min <= r.max && r.min <= top)
        .map(|&r| {
            let mut r = r;
            if r.max > top {
                r.max = match r.res {
                    0 => top,
                    res => r.min + (top - r.min) / res * res,
                };
            }
            r
        })
        .collect();
    out.sort_by_key(|r| (r.min, r.max, r.res));
    out.dedup();
    out
}

/// A UAC 1.0 device's rates: what its stereo PCM alts list, each cut to what its own packets
/// carry.
pub fn uac1_ranges(alts: &[StreamAlt], speed: UsbSpeed) -> Vec<FreqRange> {
    let mut out = Vec::new();
    for a in stereo_pcm(alts) {
        let listed: Vec<FreqRange> = match &a.rates {
            AltRates::Discrete(list) => list.iter().map(|&r| FreqRange { min: r, max: r, res: 0 }).collect(),
            AltRates::Continuous { min, max } => vec![FreqRange { min: *min, max: *max, res: 0 }],
            AltRates::FromClock => Vec::new(),
        };
        out.extend(fit_ranges(&listed, std::slice::from_ref(a), speed));
    }
    fit_ranges(&out, alts, speed)
}

/// How the stream's transfers are cut up.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RingPlan {
    /// OUT URBs in flight at the start.
    pub urbs: usize,
    /// OUT URBs allocated, which the queue may grow to after underruns.
    pub max_urbs: usize,
    pub packets: usize,
    /// Time one packet covers, µs.
    pub packet_us: u32,
    pub feedback_urbs: usize,
    pub feedback_packets: usize,
}

impl RingPlan {
    /// Audio queued at the host controller when the starting OUT URBs are all in flight.
    pub fn queued_us(&self) -> u32 {
        self.queued_us_with(self.urbs)
    }

    /// Audio queued at the host controller with `urbs` OUT URBs in flight.
    fn queued_us_with(&self, urbs: usize) -> u32 {
        urbs as u32 * self.packets as u32 * self.packet_us
    }
}

/// URBs of `URB_US` (2 ms: 16 packets on a high-speed bInterval-1 endpoint, 2 on full speed),
/// `OUT_URBS` (6) of them in flight: 12 ms queued. The thread wakes every 2 ms and has 10 ms
/// to refill before the queue runs dry, which covers the scheduling hiccups of an app thread
/// that gets no realtime priority (most Android apps don't), while one URB of a 768 kHz
/// 32-bit stream is still only 16 × 776 bytes. A phone whose scheduler still lets the queue
/// run dry gets more: `MAX_OUT_URBS` (12) are allocated up front and the queue grows into
/// them after underruns. The feedback endpoint gets the same 2 ms per URB, 2 in flight.
pub fn ring_plan(alt: &StreamAlt, speed: UsbSpeed, feedback: bool) -> Result<RingPlan, UsbAudioError> {
    let frame_us = 1_000_000 / speed.frames_per_second();
    let interval = alt.endpoint.interval;
    if !(1..=16).contains(&interval) {
        return Err(UsbAudioError::BadInterval(interval));
    }
    let packet_us = frame_us << (interval - 1);
    let packets = ((URB_US / packet_us) as usize).clamp(1, super::usbfs::MAX_ISO_PACKETS);
    let (feedback_urbs, feedback_packets) = match alt.feedback.filter(|_| feedback) {
        Some(fb) => {
            if !(1..=16).contains(&fb.interval) {
                return Err(UsbAudioError::BadInterval(fb.interval));
            }
            let fb_us = frame_us << (fb.interval - 1);
            (FEEDBACK_URBS, ((URB_US / fb_us) as usize).clamp(1, super::usbfs::MAX_ISO_PACKETS))
        }
        None => (0, 0),
    };
    Ok(RingPlan { urbs: OUT_URBS, max_urbs: MAX_OUT_URBS, packets, packet_us, feedback_urbs, feedback_packets })
}

/// `USB_REQ_GET_CONFIGURATION` (USB 2.0 §9.4.2), to a device: one byte.
fn get_configuration() -> ControlRequest {
    ControlRequest { request_type: 0x80, request: 0x08, value: 0, index: 0, data: Data::In { len: 1 } }
}

fn is_stall(e: &UsbAudioError) -> bool {
    matches!(e, UsbAudioError::Io { errno: errno::EPIPE, .. })
}

/// Ok(Some) on success, Ok(None) for a request the device refused or failed, Err only when the
/// device is gone: for queries we can do without.
pub(super) fn soft<R>(r: Result<R, UsbAudioError>) -> Result<Option<R>, UsbAudioError> {
    match r {
        Ok(v) => Ok(Some(v)),
        Err(UsbAudioError::DeviceGone) => Err(UsbAudioError::DeviceGone),
        Err(e) => {
            log::debug!("USB audio: {e}");
            Ok(None)
        }
    }
}

// ---------------------------------------------------------------------------------------------
// The device
// ---------------------------------------------------------------------------------------------

/// The transport and the interfaces held, shared by the `UsbDac` and its stream's thread:
/// whichever goes last gives the DAC back. (A [`super::Volume`] only holds a weak reference:
/// it never keeps the DAC from Android.)
pub(super) struct Shared<T: Transport> {
    t: T,
    control_interface: u8,
    /// Interfaces we claimed, in order.
    claimed: Vec<u8>,
    /// Interfaces we tried to claim: the kernel driver may be unbound from any of them.
    touched: Vec<u8>,
    gone: AtomicBool,
    /// A stream was killed under us while the device stayed ([`UsbAudioError::Interrupted`]):
    /// this handle starts no more streams. After a reset-resume the kernel may have bound its
    /// own driver to the device again, and the DAC has lost the rate we set.
    stale: AtomicBool,
    streaming: AtomicBool,
    /// What the last stream started on this handle ran, to tell whether the next one makes
    /// the DAC lock to something new (see [`LEAD_IN_MS`]). Only the starting side touches it.
    last_stream: Mutex<Option<StreamKey>>,
    /// The DAC's volume levels as our driver first found them, given back with the DAC if they
    /// were changed through us (see [`super::volume::give_back_levels`]).
    pub(super) volume_found: Mutex<Vec<super::volume::Found>>,
    /// Where they are noted while the DAC is held at full level (see [`UsbDac::keep_levels`]).
    pub(super) keeper: OnceLock<Keeper>,
    /// The vendor mode we last switched the DAC to, if we ever did. A DAC we never switched
    /// gets no vendor request at all.
    vendor: Mutex<Option<VendorMode>>,
}

/// A vendor DSD/PCM mode switch as last sent.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct VendorMode {
    switch: ModeSwitch,
    /// The streaming interface it was sent for.
    interface: u8,
    /// The mode the DAC is in; None: unknown (a request failed some other way than a
    /// refusal), so it is switched back to PCM to be sure.
    dsd: Option<bool>,
}

/// What a DAC locks to: a new one of these may mute it for a moment.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct StreamKey {
    rate: u32,
    interface: u8,
    alt_setting: u8,
    dop: bool,
    native: Option<DsdLayout>,
}

impl<T: Transport> Shared<T> {
    /// `r`, noting a vanished device.
    fn note<R>(&self, r: Result<R, UsbAudioError>) -> Result<R, UsbAudioError> {
        if let Err(UsbAudioError::DeviceGone) = r {
            self.gone.store(true, Ordering::Release);
        }
        r
    }

    /// What a URB killed with ESHUTDOWN means. The kernel gives that status both when the
    /// device is unplugged and when the host controller flushes the endpoint with the device
    /// still there: on system suspend `usb_suspend_both()` → `usb_hcd_flush_endpoint()`
    /// completes every URB in flight with it. A cheap request tells the two apart: a device
    /// that is gone fails it with ENODEV ([`UsbAudioError::DeviceGone`]); anything else
    /// (an answer, or another failure) means the stream was interrupted under a device that is
    /// still there.
    /// The device was found unplugged.
    pub(super) fn is_gone(&self) -> bool {
        self.gone.load(Ordering::Acquire)
    }

    fn shutdown_cause(&self) -> UsbAudioError {
        match self.control_in(get_configuration()) {
            Err(UsbAudioError::DeviceGone) => UsbAudioError::DeviceGone,
            r => {
                log::info!(
                    "USB audio: transfers were shut down but the DAC is still there ({}): the stream was interrupted",
                    match &r {
                        Ok(_) => "it answers".to_string(),
                        Err(e) => e.to_string(),
                    }
                );
                UsbAudioError::Interrupted
            }
        }
    }

    pub(super) fn control_in(&self, req: ControlRequest) -> Result<Vec<u8>, UsbAudioError> {
        let mut buf = vec![0; usize::from(req.length())];
        let n = self.note(self.t.control(&req, &mut buf, CONTROL_TIMEOUT_MS))?;
        buf.truncate(n);
        Ok(buf)
    }

    pub(super) fn control_out(&self, req: ControlRequest) -> Result<(), UsbAudioError> {
        self.note(self.t.control(&req, &mut [], CONTROL_TIMEOUT_MS)).map(|_| ())
    }

    fn set_interface(&self, interface: u8, alt: u8) -> Result<(), UsbAudioError> {
        self.note(self.t.set_interface(interface, alt))
    }

    /// Send `switch`'s request for DSD or PCM, then give the DAC its time to settle.
    fn send_mode(&self, switch: ModeSwitch, interface: u8, dsd: bool) -> Result<(), UsbAudioError> {
        self.control_out(switch.request(dsd, self.control_interface, interface))?;
        self.t.settle(u32::from(switch.settle_ms));
        Ok(())
    }
}

impl<T: Transport> Drop for Shared<T> {
    /// Give the DAC back to Android: put its volume back as we found it (if we changed it),
    /// release every interface, then let snd-usb-audio bind again. It binds on the AudioControl
    /// interface and claims the streaming ones itself, so all must be free first and the
    /// AudioControl one goes first; the others then answer EBUSY (already bound), which is
    /// fine.
    ///
    /// Done even when the device looks gone: that may have been judged wrongly (a reset, a
    /// flush on suspend), and on a device that really is unplugged these just fail with
    /// ENODEV, which is harmless (so it is only logged at debug level then).
    fn drop(&mut self) {
        // (Before the interfaces go: requests only reach interfaces we hold.)
        super::volume::give_back_levels(self);
        // A DAC we switched to DSD goes back as it came: in PCM. Left in DSD mode it would play
        // the system's sound as noise, so a switch back that fails twice ends in a bus reset,
        // which brings the DAC up as it powers on (once the interfaces are free, before the
        // kernel's drivers bind again).
        let vendor = *self.vendor.lock().unwrap_or_else(|p| p.into_inner());
        let mut reset = false;
        if let Some(v) = vendor.filter(|v| v.dsd != Some(false) && !self.gone.load(Ordering::Acquire))
            && let Err(e) = self.send_mode(v.switch, v.interface, false)
        {
            log::warn!("USB audio: switching the DAC back to PCM: {e}; trying again");
            if let Err(e) = self.send_mode(v.switch, v.interface, false)
                && !self.gone.load(Ordering::Acquire)
            {
                log::warn!("USB audio: switching the DAC back to PCM: {e}; resetting it");
                reset = true;
            }
        }
        let gone = self.gone.load(Ordering::Acquire);
        for &i in self.claimed.iter().rev() {
            if let Err(e) = self.t.release_interface(i) {
                if gone {
                    log::debug!("USB audio: releasing interface {i} of a device that is gone: {e}");
                } else {
                    log::warn!("USB audio: releasing interface {i}: {e}");
                }
            }
        }
        if reset && let Err(e) = self.t.reset_device() {
            log::warn!("USB audio: resetting the DAC: {e}");
        }
        let control = self.touched.iter().copied().filter(|&i| i == self.control_interface);
        let others = self.touched.iter().copied().filter(|&i| i != self.control_interface);
        for i in control.chain(others) {
            if let Err(e) = self.t.attach_kernel_driver(i) {
                log::debug!("USB audio: reattaching the kernel driver to interface {i}: {e}");
            }
        }
    }
}

/// Give a DAC that was left without its kernel driver back to it. True if it did.
///
/// When the process that holds a DAC dies (a crash, a kill, an app update), usbfs releases
/// its claims but nothing binds snd-usb-audio again: the DAC's sound card stays gone until it
/// is replugged. (Android's own list may not show it: some phones keep listing the DAC all
/// along.) So a DAC whose AudioControl interface has no driver at all is such an orphan,
/// and this lets the kernel's drivers bind again exactly as [`Shared`]'s drop does: every
/// audio interface of the configuration, AudioControl first (snd-usb-audio probes there and
/// claims the streaming ones itself, which then answer EBUSY: fine).
///
/// A DAC with any driver on its AudioControl interface (snd-usb-audio, or "usbfs": a program
/// holds it, ourselves included) is left alone. Nothing is claimed. `raw` are the device's
/// descriptors; the function and configuration are found as [`UsbDac::with_transport`] finds
/// them.
pub fn reattach_orphan<T: Transport>(t: &T, raw: &[u8]) -> Result<bool, UsbAudioError> {
    let Some(interfaces) = orphan(t, raw)? else { return Ok(false) };
    for i in interfaces {
        match t.attach_kernel_driver(i) {
            Ok(()) => {}
            Err(UsbAudioError::DeviceGone) => return Err(UsbAudioError::DeviceGone),
            Err(e) => log::debug!("USB audio: reattaching the kernel driver to interface {i}: {e}"),
        }
    }
    Ok(true)
}

/// The interfaces of an orphan (see [`reattach_orphan`]) in the order they go back; None for a
/// DAC with a driver.
fn orphan<T: Transport>(t: &T, raw: &[u8]) -> Result<Option<Vec<u8>>, UsbAudioError> {
    let device = parse(raw)?;
    let mut answer = [0u8; 1];
    let active = soft(t.control(&get_configuration(), &mut answer, CONTROL_TIMEOUT_MS))?.filter(|&n| n >= 1).map(|_| answer[0]);
    let function = pick_function(&device, active).ok_or(UsbAudioError::NoPlayback)?;
    if t.kernel_driver(function.control_interface)?.is_some() {
        return Ok(None);
    }
    let mut interfaces = vec![function.control_interface];
    for i in function.streams.iter().map(|s| s.interface).chain(audio_interfaces(raw, function.configuration)) {
        if !interfaces.contains(&i) {
            interfaces.push(i);
        }
    }
    Ok(Some(interfaces))
}

/// [`reattach_orphan`], for a DAC that may have been left at full volume (`keeper`): its volume
/// goes back first, which takes the DAC for a moment, and giving that up reattaches the drivers.
pub fn give_back_orphan<T: Transport>(t: T, raw: &[u8], speed: Option<UsbSpeed>, keeper: Keeper) -> Result<bool, UsbAudioError> {
    if !keeper.any() {
        return reattach_orphan(&t, raw);
    }
    if orphan(&t, raw)?.is_none() {
        return Ok(false);
    }
    match UsbDac::with_transport(t, raw, speed) {
        Ok(dac) => dac.keep_levels(keeper),
        Err(UsbAudioError::DeviceGone) => return Err(UsbAudioError::DeviceGone),
        Err(e) => log::warn!("USB audio: taking a DAC left at full volume, to turn it down: {e}"),
    }
    Ok(true)
}

/// [`give_back_orphan`] on the DAC behind a usbfs file descriptor (Android: as
/// [`UsbDac::open`] takes it), which is closed afterwards.
#[cfg(any(target_os = "android", target_os = "linux"))]
pub fn give_back_orphan_fd(fd: std::os::fd::OwnedFd, keeper: Keeper) -> Result<bool, UsbAudioError> {
    let t = super::usbfs::Usbfs::new(fd);
    let raw = t.read_descriptors()?;
    // (Not known: guessed. It is no reason to leave the DAC without its driver.)
    let speed = t.speed().ok().flatten();
    give_back_orphan(t, &raw, speed, keeper)
}

/// A USB DAC taken from the kernel's driver, ready to play.
pub struct UsbDac<T: Transport> {
    pub(super) shared: Arc<Shared<T>>,
    device: UsbAudioDevice,
    pub(super) function: AudioFunction,
    speed: UsbSpeed,
    rates: OnceLock<Vec<FreqRange>>,
    /// The volume control found for each input terminal's path (by terminal id), or None for
    /// none: asked once (see [`UsbDac::volume`]).
    pub(super) volumes: Mutex<Vec<(u8, Option<super::volume::Spec>)>>,
    /// Each raw alt's native rates, asked once (see [`UsbDac::raw_caps`]).
    raw_caps: Mutex<Vec<RawRates>>,
}

/// What a stream carries.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Kind {
    /// PCM or DoP, as [`Want`] says.
    Pcm(Want),
    Native(NativeSpec),
}

/// How a stream's bytes are laid out, for its render.
#[derive(Debug, Clone, Copy, PartialEq)]
pub(crate) enum Wire {
    Pcm(OutFormat),
    Native(DsdLayout),
}

#[cfg(any(target_os = "android", target_os = "linux"))]
impl UsbDac<super::usbfs::Usbfs> {
    /// Open the DAC behind a usbfs file descriptor (Android: a `dup` of
    /// `UsbDeviceConnection.getFileDescriptor()`), which is ours from now on: read its
    /// descriptors and speed, and take its audio interfaces from snd-usb-audio.
    pub fn open(fd: std::os::fd::OwnedFd) -> Result<Self, UsbAudioError> {
        let t = super::usbfs::Usbfs::new(fd);
        let raw = t.read_descriptors()?;
        let speed = t.speed()?;
        Self::with_transport(t, &raw, speed)
    }
}

impl<T: Transport> UsbDac<T> {
    /// [`UsbDac::open`] over any transport: `raw` are the device's descriptors, `speed` its bus
    /// speed if known.
    pub fn with_transport(t: T, raw: &[u8], speed: Option<UsbSpeed>) -> Result<Self, UsbAudioError> {
        let device = parse(raw)?;
        let mut shared = Shared {
            t,
            control_interface: 0,
            claimed: Vec::new(),
            touched: Vec::new(),
            gone: AtomicBool::new(false),
            stale: AtomicBool::new(false),
            streaming: AtomicBool::new(false),
            last_stream: Mutex::new(None),
            volume_found: Mutex::new(Vec::new()),
            keeper: OnceLock::new(),
            vendor: Mutex::new(None),
        };
        let active = soft(shared.control_in(get_configuration()))?.and_then(|a| a.first().copied());
        let function = pick_function(&device, active).ok_or(UsbAudioError::NoPlayback)?.clone();
        let speed = speed.unwrap_or_else(|| {
            let guess = guess_speed(&function);
            log::warn!("USB audio: the kernel doesn't report the bus speed; assuming {guess:?}");
            guess
        });
        shared.control_interface = function.control_interface;

        // The AudioControl interface (UAC 2.0 clock requests and every volume request go to
        // it, and usbfs only sends requests to interfaces we hold) and the streaming
        // interfaces we play on are needed; the rest of the function (capture, MIDI) is taken
        // so the kernel driver lets go of the whole device, but may fail.
        let mut needed = vec![function.control_interface];
        for s in &function.streams {
            if !needed.contains(&s.interface) {
                needed.push(s.interface);
            }
        }
        let others: Vec<u8> =
            audio_interfaces(raw, function.configuration).into_iter().filter(|i| !needed.contains(i)).collect();
        for &i in &needed {
            shared.touched.push(i);
            shared.note(shared.t.claim_interface(i))?;
            shared.claimed.push(i);
        }
        for &i in &others {
            shared.touched.push(i);
            match shared.note(shared.t.claim_interface(i)) {
                Ok(()) => shared.claimed.push(i),
                Err(UsbAudioError::DeviceGone) => return Err(UsbAudioError::DeviceGone),
                Err(e) => log::warn!("USB audio: couldn't take interface {i}: {e}"),
            }
        }
        log::info!(
            "USB audio: {:04x}:{:04x}, {:?} at {speed:?} speed, interfaces {:?} taken",
            device.vendor_id,
            device.product_id,
            function.uac,
            shared.claimed
        );
        Ok(Self {
            shared: Arc::new(shared),
            device,
            function,
            speed,
            rates: OnceLock::new(),
            volumes: Mutex::new(Vec::new()),
            raw_caps: Mutex::new(Vec::new()),
        })
    }

    pub fn device(&self) -> &UsbAudioDevice {
        &self.device
    }

    /// The audio function played through.
    pub fn function(&self) -> &AudioFunction {
        &self.function
    }

    pub fn speed(&self) -> UsbSpeed {
        self.speed
    }

    /// False once the device was unplugged or the handle has to be reopened (a stream was
    /// interrupted under it, see [`UsbAudioError::Interrupted`]); no stream starts after that.
    pub fn is_connected(&self) -> bool {
        !self.shared.gone.load(Ordering::Acquire) && !self.shared.stale.load(Ordering::Acquire)
    }

    /// The rates the DAC plays stereo PCM at (for [`requests::rate_ranges`]): UAC 2.0 asks
    /// every clock source the streams can reach (GET RANGE); UAC 1.0 reads the alt settings.
    /// Either way cut to what the endpoints' packets carry. Asked once, then remembered.
    /// Alt settings that need implicit feedback don't count; a DAC with only those is
    /// [`UsbAudioError::ImplicitFeedback`].
    pub fn rates(&self) -> Result<Vec<FreqRange>, UsbAudioError> {
        if only_implicit_feedback(&self.function.streams) {
            return Err(UsbAudioError::ImplicitFeedback);
        }
        if let Some(r) = self.rates.get() {
            return Ok(r.clone());
        }
        let r = match self.function.uac {
            UacVersion::Uac1 => uac1_ranges(&self.function.streams, self.speed),
            UacVersion::Uac2 => {
                let mut clocks: Vec<&ClockNode> = Vec::new();
                for node in stereo_pcm(&self.function.streams).filter_map(|a| a.clock.as_ref()) {
                    if !clocks.contains(&node) {
                        clocks.push(node);
                    }
                }
                let mut ranges = Vec::new();
                for node in clocks {
                    for s in self.reachable_sources(node, false)? {
                        match self.clock_ranges(s.id)? {
                            Some(r) => ranges.extend(r),
                            None => ranges.extend(self.clock_rate(s.id)?.map(|r| FreqRange { min: r, max: r, res: 0 })),
                        }
                    }
                }
                fit_ranges(&ranges, &self.function.streams, self.speed)
            }
        };
        Ok(self.rates.get_or_init(|| r).clone())
    }

    /// Whether DoP at `dsd_rate` can play: an alt of 24 bits or more carries `dsd_rate / 16`,
    /// and the clock runs at it.
    pub fn supports_dop(&self, dsd_rate: u32) -> Result<bool, UsbAudioError> {
        if dsd_rate == 0 || !dsd_rate.is_multiple_of(16) {
            return Ok(false);
        }
        let rate = dsd_rate / 16;
        let alt = choose_alt(&self.function.streams, self.speed, Want { rate, source_bits: 24, dop: true });
        Ok(alt.is_ok() && self.rates()?.iter().any(|r| r.contains(rate)))
    }

    /// The sample format a stream for `want` will take, known before starting it (to build
    /// the render callback): the same choice [`UsbDac::start`] makes, from the descriptors.
    #[cfg_attr(
        not(any(test, target_os = "android")),
        expect(dead_code, reason = "only android_out drives USB DACs itself so far")
    )]
    pub(crate) fn out_format(&self, want: Want) -> Result<OutFormat, UsbAudioError> {
        let alt = choose_alt(&self.function.streams, self.speed, want)?;
        out_format_for(alt).ok_or(UsbAudioError::NoAlt { rate: want.rate, dop: want.dop })
    }

    /// The interface and alt setting a stream for `want` will take, known before starting it: the
    /// same choice [`UsbDac::start`] makes.
    #[cfg_attr(
        not(any(test, target_os = "android")),
        expect(dead_code, reason = "only android_out drives USB DACs itself so far")
    )]
    pub(crate) fn alt_for(&self, want: Want) -> Result<(u8, u8), UsbAudioError> {
        choose_alt(&self.function.streams, self.speed, want).map(|a| (a.interface, a.alt_setting))
    }

    /// Set the DAC up for `want` and start streaming. `render` fills each transfer: it gets
    /// the bytes of `frames` interleaved stereo frames in [`UsbStream::out_format`] and must
    /// fill them all, with silence of the stream's format for [`Fill::Idle`] (the lead-in, see
    /// [`StreamInfo::lead_in_frames`]) and the music for [`Fill::Audio`]; it runs on the
    /// streaming thread, which is realtime. `on_error` is called at most once, from that
    /// thread, if the stream dies on its own (not when it is dropped): it must not drop the
    /// stream. For DoP, `want.rate` is the PCM carrier rate (DSD / 16).
    pub fn start(&self, want: Want, render: Render, on_error: OnError) -> Result<UsbStream, UsbAudioError> {
        self.start_kind(Kind::Pcm(want), render, on_error)
    }

    /// Start native DSD at `spec.dsd` on the raw alt of `spec.profile`: the vendor switch if
    /// the profile has one, the raw alt's own clock at the wire's frame rate
    /// ([`NativeSpec::frame_rate`]), then the alt. `render` gets the bytes of `frames` wire
    /// frames already filled with the layout's DSD silence; for [`Fill::Idle`] it leaves them
    /// so, for [`Fill::Audio`] it writes the music over them (with a
    /// [`super::dsd::NativePacker`]). Dropping the stream plays `lead_out_ms` of silence
    /// before it stops, so the DAC never hears the signal cut off.
    pub fn start_native(&self, spec: NativeSpec, render: Render, on_error: OnError) -> Result<UsbStream, UsbAudioError> {
        self.start_kind(Kind::Native(spec), render, on_error)
    }

    /// The native DSD rates of the profile's raw alt: those of the ten its own clock runs
    /// (GET RANGE, or a programmable clock that doesn't say) and its packets carry, and those
    /// the clock lists but the packets can't carry. Nothing is set: the rate is checked when a
    /// stream starts. Asked once per alt, then remembered.
    pub fn raw_caps(&self, profile: &super::dsd::DsdProfile) -> Result<RawRates, UsbAudioError> {
        let key = (profile.interface, profile.alt_setting);
        let cached = self.raw_caps.lock().unwrap_or_else(|p| p.into_inner()).iter().find(|r| (r.interface, r.alt_setting) == key).cloned();
        if let Some(r) = cached {
            return Ok(r);
        }
        let Some(alt) = super::dsd::profile::raw_alts(&self.function.streams, profile.layout)
            .find(|a| (a.interface, a.alt_setting) == key)
            .cloned()
        else {
            return Ok(RawRates { interface: key.0, alt_setting: key.1, ..Default::default() });
        };
        // What the clock runs: its ranges; the current rate of a fixed clock that gives none
        // (none if it doesn't say that either); anything for one that can be set but doesn't
        // say. (An external clock counts whether
        // or not it is locked now, as for PCM: the start checks that.) What it answered goes
        // to the report as it was.
        let mut caps = RawRates { interface: key.0, alt_setting: key.1, ..Default::default() };
        let mut runs: Vec<FreqRange> = Vec::new();
        let mut open = false;
        if let Some(node) = &alt.clock {
            for s in self.reachable_sources(node, true)? {
                match self.clock_ranges(s.id)? {
                    Some(r) => {
                        caps.clock_ranges.extend(r.iter().map(|r| {
                            if r.min == r.max { r.min.to_string() } else { format!("{}–{}/{}", r.min, r.max, r.res) }
                        }));
                        runs.extend(r);
                    }
                    None if s.frequency == Access::Programmable => {
                        caps.clock_ranges.push(format!("clock {} gives no range", s.id));
                        open = true;
                    }
                    // A fixed clock runs what it says it runs, and nothing if it doesn't say.
                    None => match self.clock_rate(s.id)? {
                        Some(r) => {
                            caps.clock_ranges.push(format!("fixed at {r} (no range given)"));
                            runs.push(FreqRange { min: r, max: r, res: 0 });
                        }
                        None => caps.clock_ranges.push(format!("fixed clock {} says nothing", s.id)),
                    },
                }
            }
        }
        for dsd in DsdRate::ALL {
            let frame = profile.layout.frame_rate(dsd);
            // UAC 2.0 sets the rate on the alt's clock: none, no rate. UAC 1.0 on the endpoint.
            let clock = match self.function.uac {
                UacVersion::Uac2 => alt.clock.is_some() && (open || runs.iter().any(|r| r.contains(frame))),
                UacVersion::Uac1 => true,
            };
            if !clock || !alt.rates.allows(frame) {
                continue;
            }
            if Pacer::for_alt(&alt, frame, self.speed).is_ok() {
                caps.rates.push(dsd);
            } else {
                caps.too_big.push(dsd);
            }
        }
        log::info!(
            "USB audio: raw alt {} of interface {}: native {:?}, too big for its packets {:?}",
            caps.alt_setting,
            caps.interface,
            caps.rates.iter().map(|r| r.to_string()).collect::<Vec<_>>(),
            caps.too_big.iter().map(|r| r.to_string()).collect::<Vec<_>>()
        );
        self.raw_caps.lock().unwrap_or_else(|p| p.into_inner()).push(caps.clone());
        Ok(caps)
    }

    fn start_kind(&self, kind: Kind, render: Render, on_error: OnError) -> Result<UsbStream, UsbAudioError> {
        if self.shared.gone.load(Ordering::Acquire) {
            return Err(UsbAudioError::DeviceGone);
        }
        if self.shared.stale.load(Ordering::Acquire) {
            return Err(UsbAudioError::Interrupted);
        }
        if self.shared.streaming.swap(true, Ordering::AcqRel) {
            return Err(UsbAudioError::AlreadyStreaming);
        }
        let r = self.start_stream(kind, render, on_error);
        if r.is_err() {
            self.shared.streaming.store(false, Ordering::Release);
        }
        r
    }

    fn start_stream(&self, kind: Kind, render: Render, on_error: OnError) -> Result<UsbStream, UsbAudioError> {
        // (rate, DoP, lead-in ms, lead-out ms, vendor switch); PCM and DoP as they always were.
        let (alt, wire, (rate, dop, lead_in_ms, lead_out_ms, switch)) = match kind {
            Kind::Pcm(want) => {
                let alt = choose_alt(&self.function.streams, self.speed, want)?.clone();
                let format = out_format_for(&alt).ok_or(UsbAudioError::NoAlt { rate: want.rate, dop: want.dop })?;
                (alt, Wire::Pcm(format), (want.rate, want.dop, LEAD_IN_MS, 0, None))
            }
            Kind::Native(n) => {
                // Only a rate the raw alt's clock was shown to run: the checks below are made
                // for PCM and take a fixed clock that says nothing at its word.
                if !self.raw_caps(&n.profile)?.rates.contains(&n.dsd) {
                    return Err(UsbAudioError::NoNativeAlt { dsd: n.dsd.hz() });
                }
                let alt = choose_raw_alt(&self.function.streams, self.speed, n.dsd, &n.profile)?.clone();
                let p = n.profile;
                (alt, Wire::Native(p.layout), (n.frame_rate(), false, u32::from(p.lead_in_ms), u32::from(p.lead_out_ms), p.mode_switch))
            }
        };
        let native = match wire {
            Wire::Native(layout) => Some(layout),
            Wire::Pcm(_) => None,
        };
        let feedback = feedback_mode(&alt);
        let mut plan = ring_plan(&alt, self.speed, feedback == Feedback::Explicit)?;
        if native.is_some() {
            (plan.urbs, plan.max_urbs) = (NATIVE_OUT_URBS, NATIVE_MAX_OUT_URBS);
        }
        let pacer = Pacer::for_alt(&alt, rate, self.speed)?;
        let decoder = (feedback == Feedback::Explicit).then(|| FeedbackDecoder::new(rate, self.speed));

        // A lead-in unless the last stream on this handle ran the same thing (the DAC is still
        // locked to it). Forgotten until this one has started: after a failed start the DAC's
        // state is unknown.
        let key = StreamKey { rate, interface: alt.interface, alt_setting: alt.alt_setting, dop, native };
        let last = self.shared.last_stream.lock().unwrap_or_else(|p| p.into_inner()).take();
        let lead_in_frames = if last == Some(key) { 0 } else { u64::from(rate) * u64::from(lead_in_ms) / 1000 };
        let lead_out_frames = u64::from(rate) * u64::from(lead_out_ms) / 1000;

        if let Err(e) = self.configure(&alt, rate, switch, native.is_some()) {
            if self.is_connected() {
                let _ = self.shared.set_interface(alt.interface, 0);
            }
            return Err(e);
        }

        let control = Arc::new(StreamControl {
            running: AtomicBool::new(true),
            queued_us: AtomicU32::new(plan.queued_us()),
            ..Default::default()
        });
        let (tx, rx) = mpsc::sync_channel(1);
        let job = Job {
            shared: self.shared.clone(),
            control: control.clone(),
            alt: alt.clone(),
            rate,
            plan,
            pacer,
            decoder,
            render,
            lead_in_frames,
            idle: native.map_or(0, |l| l.idle()),
            lead_out_frames,
        };
        let spawned = std::thread::Builder::new().name("usb-audio".into()).spawn(move || run(job, on_error, tx));
        let thread = match spawned {
            Ok(h) => h,
            Err(e) => {
                let _ = self.shared.set_interface(alt.interface, 0);
                return Err(UsbAudioError::Io { op: "starting the streaming thread", errno: e.raw_os_error().unwrap_or(0) });
            }
        };
        match rx.recv() {
            Ok(Ok(())) => {}
            Ok(Err(e)) => {
                let _ = thread.join();
                return Err(e);
            }
            Err(_) => {
                let _ = thread.join();
                return Err(UsbAudioError::Io { op: "the streaming thread ended", errno: 0 });
            }
        }
        let info = StreamInfo {
            rate,
            channels: 2,
            bit_resolution: alt.bit_resolution,
            subslot_bytes: alt.subslot_bytes,
            interface: alt.interface,
            alt_setting: alt.alt_setting,
            speed: self.speed,
            feedback,
            urbs: plan.urbs,
            packets_per_urb: plan.packets,
            queued_us: plan.queued_us(),
            lead_in_frames,
            native,
        };
        log::info!(
            "USB audio: {} Hz on alt {} ({} bits in {} bytes), {:?} feedback, {} URBs of {} packets ({} µs queued), {} frames of lead-in",
            info.rate,
            info.alt_setting,
            info.bit_resolution,
            info.subslot_bytes,
            info.feedback,
            info.urbs,
            info.packets_per_urb,
            info.queued_us,
            info.lead_in_frames
        );
        if let Some(layout) = native {
            log::info!("USB audio: native DSD, {}", super::dsd::report::wire_line(layout, DsdRate::from_hz(rate * 8 * layout.subslot_bytes() as u32).unwrap_or(DsdRate::DSD64)));
        }
        *self.shared.last_stream.lock().unwrap_or_else(|p| p.into_inner()) = Some(key);
        Ok(UsbStream { info, wire, fps: self.speed.frames_per_second(), control, thread: Some(thread) })
    }

    /// The start sequence: deselect the alt setting first; UAC 1.0 selects the alt before setting the rate (its rate lives on the
    /// endpoint, which only exists in the alt), UAC 2.0 sets the clock first and selects the
    /// alt last.
    ///
    /// Between the two, the DAC's vendor DSD/PCM mode where its profile has a switch: DSD for
    /// a native stream that wants it, PCM again for any other stream once we switched it to
    /// DSD. A DAC we never switched gets no vendor request.
    ///
    /// `native`: the clock is chosen on evidence only (see [`UsbDac::source_can`]).
    fn configure(&self, alt: &StreamAlt, rate: u32, switch: Option<ModeSwitch>, native: bool) -> Result<(), UsbAudioError> {
        self.shared.set_interface(alt.interface, 0)?;
        self.vendor_mode(alt.interface, switch)?;
        match self.function.uac {
            UacVersion::Uac1 => {
                self.shared.set_interface(alt.interface, alt.alt_setting)?;
                self.set_rate_uac1(alt, rate)
            }
            UacVersion::Uac2 => {
                self.set_rate_uac2(alt, rate, native)?;
                self.shared.set_interface(alt.interface, alt.alt_setting)
            }
        }
    }

    /// Put the DAC in the vendor mode the next stream needs (see [`UsbDac::configure`]).
    ///
    /// A request the DAC refuses (a stall) changed nothing: what we knew stands. One that
    /// failed otherwise (a timeout) may have gone through: the mode is unknown then, and no
    /// PCM stream starts until a switch back to PCM went through (the next start, or giving
    /// the DAC back, tries again): PCM into a DAC that may be in DSD mode would be noise.
    fn vendor_mode(&self, interface: u8, switch: Option<ModeSwitch>) -> Result<(), UsbAudioError> {
        let mut vendor = self.shared.vendor.lock().unwrap_or_else(|p| p.into_inner());
        match (switch, *vendor) {
            (Some(m), current) => {
                let want = VendorMode { switch: m, interface, dsd: Some(true) };
                if current != Some(want) {
                    log::info!("USB audio: switching the DAC to DSD (vendor request {:#04x}), {} ms to settle", m.request, m.settle_ms);
                    match self.shared.send_mode(m, interface, true) {
                        Ok(()) => *vendor = Some(want),
                        Err(e) => {
                            // Unknown now, unless refused; an earlier switch still to undo
                            // stays remembered.
                            if !is_stall(&e) && current.is_none_or(|c| c.dsd == Some(false)) {
                                *vendor = Some(VendorMode { dsd: None, ..want });
                            }
                            return Err(e);
                        }
                    }
                }
            }
            (None, Some(v)) if v.dsd != Some(false) => {
                log::info!("USB audio: switching the DAC back to PCM");
                match self.shared.send_mode(v.switch, v.interface, false) {
                    Ok(()) => *vendor = Some(VendorMode { dsd: Some(false), ..v }),
                    Err(e) => {
                        if !is_stall(&e) {
                            *vendor = Some(VendorMode { dsd: None, ..v });
                        }
                        return Err(e);
                    }
                }
            }
            (None, _) => {}
        }
        Ok(())
    }

    /// UAC 1.0 rate (§5.2.3.2.3.1): SET CUR on the endpoint if it has the control, then read it
    /// back. Devices that can't be read back (a STALL, an error, or 0) are trusted, since many
    /// don't implement GET CUR; one that reads back another rate is not.
    fn set_rate_uac1(&self, alt: &StreamAlt, rate: u32) -> Result<(), UsbAudioError> {
        if !alt.rates.allows(rate) {
            return Err(UsbAudioError::RateUnsupported { rate });
        }
        if !alt.endpoint.sam_freq_control {
            return Ok(());
        }
        let ep = alt.endpoint.address;
        match self.shared.control_out(uac1::set_sam_freq(ep, rate)) {
            Err(e) if is_stall(&e) => return Err(UsbAudioError::RateNotAccepted { rate, got: None }),
            r => r?,
        }
        let mut last = None;
        for _ in 0..RATE_TRIES {
            match soft(self.shared.control_in(uac1::get_sam_freq(ep)).and_then(|a| uac1::parse_sam_freq(&a)))? {
                None | Some(0) => {
                    log::info!("USB audio: the DAC doesn't read its rate back; trusting {rate} Hz");
                    return Ok(());
                }
                Some(r) if r == rate => return Ok(()),
                Some(r) => {
                    last = Some(r);
                    self.shared.t.settle(SETTLE_MS);
                }
            }
        }
        Err(UsbAudioError::RateNotAccepted { rate, got: last })
    }

    /// UAC 2.0: find the clock source for the rate (through selectors), set it, check it.
    fn set_rate_uac2(&self, alt: &StreamAlt, rate: u32, strict: bool) -> Result<(), UsbAudioError> {
        let node = alt.clock.as_ref().ok_or(UsbAudioError::RateUnsupported { rate })?;
        let source = self.route_clock(node, rate, strict)?.ok_or(UsbAudioError::RateUnsupported { rate })?;
        self.set_clock_rate(&source, rate)
    }

    /// The clock source under `node` that will run `rate`, switching selectors on the way if
    /// the input they have selected can't: keep the current pin if it works, else try the others
    /// and select the first that does. "Works" is judged by the source's rate range, not only
    /// its validity, since a DAC may have one clock per rate family behind a selector (UAC 2.0
    /// §4.7.2.2). Multipliers pass through: the rate is set on the source.
    fn route_clock(&self, node: &ClockNode, rate: u32, strict: bool) -> Result<Option<ClockSource>, UsbAudioError> {
        match node {
            ClockNode::Source(s) => Ok(self.source_can(s, rate, strict)?.then_some(*s)),
            ClockNode::Multiplier { input, .. } => self.route_clock(input, rate, strict),
            ClockNode::Missing(_) => Ok(None),
            ClockNode::Selector { inputs, .. } if inputs.len() == 1 => self.route_clock(&inputs[0], rate, strict),
            ClockNode::Selector { id, control, inputs } => {
                let current = self.selector_pin(*id)?.map(usize::from).filter(|p| (1..=inputs.len()).contains(p));
                if let Some(pin) = current
                    && let Some(s) = self.route_clock(&inputs[pin - 1], rate, strict)?
                {
                    return Ok(Some(s));
                }
                if *control != Access::Programmable {
                    return Ok(None);
                }
                for (i, input) in inputs.iter().enumerate() {
                    let pin = i + 1;
                    if Some(pin) == current {
                        continue;
                    }
                    let Some(s) = self.route_clock(input, rate, strict)? else { continue };
                    if self.select_pin(*id, pin as u8)? {
                        log::info!("USB audio: clock selector {id} set to input {pin} (clock {}) for {rate} Hz", s.id);
                        return Ok(Some(s));
                    }
                }
                Ok(None)
            }
        }
    }

    /// Whether clock source `s` can run `rate`: its RANGE says so, or (no RANGE answer) it is
    /// programmable, or it already runs at it. An external clock must also be valid (locked to
    /// its input, CS_CLOCK_VALID_CONTROL): an invalid clock doesn't run at all.
    ///
    /// `strict` (native DSD): a clock we can't set must say it runs `rate` now. One that lists
    /// the rate but runs another (an external clock given another rate now) isn't the DAC
    /// turning the rate down, and one that doesn't say isn't evidence: not that source.
    fn source_can(&self, s: &ClockSource, rate: u32, strict: bool) -> Result<bool, UsbAudioError> {
        if s.kind == ClockKind::External && s.validity != Access::None && self.clock_valid(s.id)? == Some(false) {
            return Ok(false);
        }
        if strict && s.frequency != Access::Programmable {
            return Ok(self.clock_rate(s.id)? == Some(rate));
        }
        Ok(match self.clock_ranges(s.id)? {
            Some(ranges) => ranges.iter().any(|r| r.contains(rate)),
            None => s.frequency == Access::Programmable || self.clock_rate(s.id)?.is_none_or(|r| r == rate),
        })
    }

    /// Every clock source the streams can be switched to under `node`: all inputs of a
    /// programmable selector, only the selected one of a fixed selector.
    ///
    /// `startable`: only sources a stream can be started on. A fixed selector that doesn't say
    /// which input it has may have any (so all count, for PCM's rate list as before), but no
    /// stream starts through it.
    fn reachable_sources(&self, node: &ClockNode, startable: bool) -> Result<Vec<ClockSource>, UsbAudioError> {
        Ok(match node {
            ClockNode::Source(s) => vec![*s],
            ClockNode::Multiplier { input, .. } => self.reachable_sources(input, startable)?,
            ClockNode::Missing(_) => Vec::new(),
            ClockNode::Selector { id, control, inputs } => {
                let pin = match control {
                    Access::Programmable => None,
                    _ if inputs.len() == 1 => None,
                    _ => match self.selector_pin(*id)?.map(usize::from).filter(|p| (1..=inputs.len()).contains(p)) {
                        None if startable => return Ok(Vec::new()),
                        pin => pin,
                    },
                };
                match pin {
                    Some(p) => self.reachable_sources(&inputs[p - 1], startable)?,
                    None => {
                        let mut out = Vec::new();
                        for input in inputs {
                            out.extend(self.reachable_sources(input, startable)?);
                        }
                        out
                    }
                }
            }
        })
    }

    /// A clock source's rates (GET RANGE, asking the subrange count first).
    /// None when the device doesn't answer.
    fn clock_ranges(&self, clock: u8) -> Result<Option<Vec<FreqRange>>, UsbAudioError> {
        let iface = self.function.control_interface;
        let Some(head) = soft(self.shared.control_in(uac2::get_sam_freq_range(clock, iface, uac2::range_len(0, 4))))? else {
            return Ok(None);
        };
        let n = match uac2::parse_range_count(&head) {
            Ok(0) | Err(_) => return Ok(None),
            Ok(n) => n.min(MAX_SUBRANGES),
        };
        let full = soft(self.shared.control_in(uac2::get_sam_freq_range(clock, iface, uac2::range_len(n, 4))))?;
        Ok(full.and_then(|a| uac2::parse_freq_ranges(&a).ok()).filter(|r| !r.is_empty()))
    }

    fn clock_rate(&self, clock: u8) -> Result<Option<u32>, UsbAudioError> {
        let iface = self.function.control_interface;
        soft(self.shared.control_in(uac2::get_sam_freq(clock, iface)).and_then(|a| uac2::parse_sam_freq(&a)))
    }

    fn clock_valid(&self, clock: u8) -> Result<Option<bool>, UsbAudioError> {
        let iface = self.function.control_interface;
        soft(self.shared.control_in(uac2::get_clock_valid(clock, iface)).and_then(|a| requests::parse_bool(&a)))
    }

    fn selector_pin(&self, selector: u8) -> Result<Option<u8>, UsbAudioError> {
        let iface = self.function.control_interface;
        soft(self.shared.control_in(uac2::get_clock_selector(selector, iface)).and_then(|a| requests::parse_u8(&a)))
    }

    /// Select a clock selector's input (CX_CLOCK_SELECTOR_CONTROL): SET CUR, then read it back.
    fn select_pin(&self, selector: u8, pin: u8) -> Result<bool, UsbAudioError> {
        let iface = self.function.control_interface;
        if soft(self.shared.control_out(uac2::set_clock_selector(selector, iface, pin)))?.is_none() {
            return Ok(false);
        }
        Ok(match self.selector_pin(selector)? {
            Some(p) if p != pin => {
                log::warn!("USB audio: clock selector {selector} set to {pin} reads back {p}");
                false
            }
            _ => true,
        })
    }

    /// UAC 2.0/3.0 rate (CS_SAM_FREQ_CONTROL): read the rate, SET CUR it if it differs and the
    /// control is programmable, read it back, then check the clock's validity. A bit-perfect
    /// player can't carry on after a mismatch, so a rate that never reads
    /// back right (after `RATE_TRIES` reads) is an error. A rate or validity that can't be read
    /// at all is trusted.
    fn set_clock_rate(&self, s: &ClockSource, rate: u32) -> Result<(), UsbAudioError> {
        let iface = self.function.control_interface;
        let before = self.clock_rate(s.id)?;
        if before != Some(rate) {
            if s.frequency == Access::Programmable {
                match self.shared.control_out(uac2::set_sam_freq(s.id, iface, rate)) {
                    // (A stalled SET says nothing of what the clock runs at: the rate read before
                    // it is no readback, and a stall can pass. As for UAC 1.0, no rate is given.)
                    Err(e) if is_stall(&e) => return Err(UsbAudioError::RateNotAccepted { rate, got: None }),
                    r => r?,
                }
            } else if before.is_some() {
                return Err(UsbAudioError::RateNotAccepted { rate, got: before });
            }
            let mut last = before;
            let mut ok = false;
            for _ in 0..RATE_TRIES {
                match self.clock_rate(s.id)? {
                    Some(r) if r == rate => {
                        ok = true;
                        break;
                    }
                    Some(r) => {
                        last = Some(r);
                        self.shared.t.settle(SETTLE_MS);
                    }
                    None => {
                        log::info!("USB audio: clock {} doesn't read its rate back; trusting {rate} Hz", s.id);
                        ok = true;
                        break;
                    }
                }
            }
            if !ok {
                return Err(UsbAudioError::RateNotAccepted { rate, got: last });
            }
        }
        if s.validity != Access::None {
            for _ in 0..VALID_TRIES {
                match self.clock_valid(s.id)? {
                    Some(false) => self.shared.t.settle(SETTLE_MS),
                    Some(true) => return Ok(()),
                    None => {
                        log::info!("USB audio: clock {} doesn't say whether it is valid; trusting it", s.id);
                        return Ok(());
                    }
                }
            }
            return Err(UsbAudioError::RateNotAccepted { rate, got: None });
        }
        Ok(())
    }
}

// ---------------------------------------------------------------------------------------------
// The stream
// ---------------------------------------------------------------------------------------------

/// What [`Render`] writes into a transfer.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Fill {
    /// Silence in the stream's format, taking nothing from the music: the lead-in while the
    /// DAC locks. For DoP that is the DSD idle pattern under the markers, which must run on
    /// unbroken into the music that follows (a raw zero would drop the DAC out of DSD).
    Idle,
    /// The music.
    Audio,
}

/// Fills `frames` interleaved stereo frames into the bytes given, in the stream's format, as
/// [`Fill`] says.
pub type Render = Box<dyn FnMut(&mut [u8], usize, Fill) + Send>;
/// Told why the stream died.
pub type OnError = Box<dyn FnOnce(UsbAudioError) + Send>;

/// What a stream plays.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StreamInfo {
    pub rate: u32,
    pub channels: u32,
    /// Significant bits of the alt setting (bBitResolution).
    pub bit_resolution: u8,
    /// Bytes per sample on the wire.
    pub subslot_bytes: u8,
    pub interface: u8,
    pub alt_setting: u8,
    pub speed: UsbSpeed,
    pub feedback: Feedback,
    pub urbs: usize,
    pub packets_per_urb: usize,
    /// Audio queued at the host controller at the start (the latency we add); it may grow
    /// after underruns, see [`StreamStats::queued_us`].
    pub queued_us: u32,
    /// Frames of silence ([`Fill::Idle`]) sent ahead of the music, rounded up to whole
    /// transfers: 300 ms' worth when the DAC locks to a new rate, alt setting or DoP, 0 for
    /// a stream that runs the same as the last one on this DAC.
    pub lead_in_frames: u64,
    /// Native DSD: the wire layout (`rate` is then the wire's frame rate, DSD / bits of a
    /// subslot). None for PCM and DoP.
    pub native: Option<DsdLayout>,
}

/// Counters a stream keeps, for logs and the interface.
#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub struct StreamStats {
    /// Audio queued at the host controller now, µs: the starting [`StreamInfo::queued_us`],
    /// more once the queue has grown after underruns.
    pub queued_us: u32,
    /// Times the queue at the host controller ran dry or packets went out late.
    pub underruns: u64,
    /// Packets the host controller reported an error for.
    pub packet_errors: u64,
    /// Transfers that failed as a whole.
    pub urb_errors: u64,
    /// Frames sent.
    pub frames: u64,
    /// The rate the DAC asks for on its feedback endpoint, Hz.
    pub feedback_hz: Option<f64>,
}

#[derive(Default)]
struct StreamControl {
    stop: AtomicBool,
    running: AtomicBool,
    underruns: AtomicU64,
    packet_errors: AtomicU64,
    urb_errors: AtomicU64,
    frames: AtomicU64,
    feedback_q16: AtomicU32,
    queued_us: AtomicU32,
}

/// A playing stream. Dropping it stops it: the transfers are cancelled and reaped, the
/// interface goes back to alt 0, and the thread is joined (within about a second even if the
/// device stopped answering).
pub struct UsbStream {
    info: StreamInfo,
    wire: Wire,
    fps: u32,
    control: Arc<StreamControl>,
    thread: Option<JoinHandle<()>>,
}

impl UsbStream {
    pub fn info(&self) -> &StreamInfo {
        &self.info
    }

    /// The sample format `render` writes; None for native DSD (see [`UsbStream::wire`]).
    #[cfg_attr(
        not(any(test, target_os = "android")),
        expect(dead_code, reason = "only android_out drives USB DACs itself so far")
    )]
    pub(crate) fn out_format(&self) -> Option<OutFormat> {
        match self.wire {
            Wire::Pcm(f) => Some(f),
            Wire::Native(_) => None,
        }
    }

    /// How `render` lays out the stream's bytes.
    #[cfg(test)]
    pub(crate) fn wire(&self) -> Wire {
        self.wire
    }

    pub fn stats(&self) -> StreamStats {
        let c = &self.control;
        let q16 = c.feedback_q16.load(Ordering::Relaxed);
        StreamStats {
            queued_us: c.queued_us.load(Ordering::Relaxed),
            underruns: c.underruns.load(Ordering::Relaxed),
            packet_errors: c.packet_errors.load(Ordering::Relaxed),
            urb_errors: c.urb_errors.load(Ordering::Relaxed),
            frames: c.frames.load(Ordering::Relaxed),
            feedback_hz: (q16 != 0).then(|| f64::from(q16) / 65_536.0 * f64::from(self.fps)),
        }
    }

    /// False once the stream died on its own (after `on_error`).
    pub fn is_running(&self) -> bool {
        self.control.running.load(Ordering::Acquire)
    }
}

impl Drop for UsbStream {
    fn drop(&mut self) {
        self.control.stop.store(true, Ordering::Release);
        if let Some(h) = self.thread.take() {
            // Dropped from its own thread (inside on_error, against the rules): it ends by
            // itself, joining it would deadlock.
            if h.thread().id() != std::thread::current().id() {
                let _ = h.join();
            }
        }
    }
}

/// Everything the streaming thread owns (but `on_error`, which [`run`] keeps out of reach of
/// a panic).
struct Job<T: Transport> {
    shared: Arc<Shared<T>>,
    control: Arc<StreamControl>,
    alt: StreamAlt,
    /// The nominal rate, Hz.
    rate: u32,
    plan: RingPlan,
    pacer: Pacer,
    decoder: Option<FeedbackDecoder>,
    render: Render,
    lead_in_frames: u64,
    /// The byte every transfer is filled with before `render`: 0 for PCM and DoP, the
    /// layout's DSD silence for native.
    idle: u8,
    /// Frames of silence played after a stop before the stream ends: native DSD only.
    lead_out_frames: u64,
}

/// Raise the streaming thread's priority as far as allowed: SCHED_FIFO at a low priority
/// (Android apps rarely may), else nice −19 (Android's THREAD_PRIORITY_URGENT_AUDIO).
#[cfg(any(target_os = "android", target_os = "linux"))]
fn raise_priority() -> &'static str {
    // SAFETY: plain syscalls on the calling thread with a valid sched_param.
    unsafe {
        let mut p: libc::sched_param = std::mem::zeroed();
        p.sched_priority = 2;
        if libc::sched_setscheduler(0, libc::SCHED_FIFO, &p) == 0 {
            return "SCHED_FIFO 2";
        }
        if libc::setpriority(libc::PRIO_PROCESS as _, libc::gettid() as _, -19) == 0 {
            return "nice -19";
        }
    }
    "normal priority (no SCHED_FIFO, no nice -19)"
}

#[cfg(not(any(target_os = "android", target_os = "linux")))]
fn raise_priority() -> &'static str {
    "normal priority"
}

static PRIORITY_LOGGED: AtomicBool = AtomicBool::new(false);

/// Hand `u` to the device.
fn submit<T: Transport>(t: &T, u: &mut IsoUrb) -> Result<(), UsbAudioError> {
    // SAFETY: `u`'s header, descriptors and buffer are heap memory it owns, freed only once
    // reaped (an IsoUrb dropped while submitted leaks them), and nothing touches them until
    // the URB is reaped.
    unsafe { t.submit_urb(u.as_ptr())? };
    u.set_submitted(true);
    Ok(())
}

/// What fills the OUT transfers: the pacing, the renderer, and what is left of the lead-in.
struct Feed {
    pacer: Pacer,
    render: Render,
    packets: usize,
    frame_bytes: u32,
    /// Frames of lead-in still to send. Whole transfers of [`Fill::Idle`] go out until it is
    /// used up (the last one may run past it), then [`Fill::Audio`].
    lead_in_left: u64,
    /// The stream's silence byte (see [`Job::idle`]).
    idle: u8,
    /// The lead-out: silence only, `render` no longer called.
    draining: bool,
}

impl Feed {
    /// Pace the next OUT transfer and render into it. The bytes are filled with the stream's
    /// silence first, so a render that leaves some unwritten sends silence, never an earlier
    /// transfer's audio. Returns the frames it holds.
    fn fill(&mut self, u: &mut IsoUrb, control: &StreamControl) -> u32 {
        let mut frames = 0u32;
        let (pacer, frame_bytes) = (&mut self.pacer, self.frame_bytes);
        let data = u.prepare_out(self.packets, || {
            let n = pacer.next_frames();
            frames += n;
            n * frame_bytes
        });
        data.fill(self.idle);
        if !self.draining {
            let what = if self.lead_in_left > 0 {
                self.lead_in_left = self.lead_in_left.saturating_sub(u64::from(frames));
                Fill::Idle
            } else {
                Fill::Audio
            };
            (self.render)(data, frames as usize, what);
        }
        control.frames.fetch_add(u64::from(frames), Ordering::Relaxed);
        frames
    }
}

/// A native stream's lead-out, from the stop on: silence goes out until `frames` of it have
/// played (everything queued before it has then played too), or the deadline.
struct Drain {
    frames: u64,
    played: u64,
    deadline: Instant,
}

/// Logs each kind of trouble once per stream; the counters keep the rest.
#[derive(Default)]
struct Seen {
    late: bool,
    packet: bool,
    urb: bool,
    feedback: bool,
}

/// The streaming thread: [`stream`], then `on_error` if the stream died on its own.
///
/// A panic in the stream (in `render`, or one of our own checks) is caught, so the DAC isn't
/// left marked as streaming with its interface on a playing alt: the interface goes back to
/// alt 0, the handle is free for the next stream, and `on_error` hears of it like any other
/// failure. Transfers still submitted are leaked as on any stop that can't reap them (the
/// kernel may still write into them). A panic before `start` heard back is reported by
/// `start` itself (the channel closes), not through `on_error`.
fn run<T: Transport>(job: Job<T>, on_error: OnError, ready: mpsc::SyncSender<Result<(), UsbAudioError>>) {
    let shared = job.shared.clone();
    let control = job.control.clone();
    let interface = job.alt.interface;
    let started = AtomicBool::new(false);
    let fatal = match catch_unwind(AssertUnwindSafe(|| stream(job, ready, &started))) {
        Ok(fatal) => fatal,
        Err(_) => {
            log::error!("USB audio: the streaming thread panicked; stream stopped");
            if !shared.gone.load(Ordering::Acquire)
                && let Err(e) = shared.set_interface(interface, 0)
            {
                log::warn!("USB audio: back to alt 0: {e}");
            }
            shared.streaming.store(false, Ordering::Release);
            control.running.store(false, Ordering::Release);
            started.load(Ordering::Acquire).then_some(UsbAudioError::Io { op: "the streaming thread panicked", errno: 0 })
        }
    };
    let stopped = control.stop.load(Ordering::Acquire);
    // The DAC is given back here if the `UsbDac` went first, before anyone hears of the end.
    drop(shared);
    if let Some(e) = fatal
        && !stopped
    {
        on_error(e);
    }
}

/// Prime the ring, report to `start` (setting `started` once it heard all is well), then
/// reap, refill and resubmit until told to stop or the device fails. Returns why it failed.
///
/// The queue starts with `plan.urbs` OUT URBs in flight. An underrun seen here (the queue ran
/// dry, or packets went out late) means this thread wasn't scheduled in time, so two more of
/// the `plan.max_urbs` allocated go into the queue, at most once per second of audio sent:
/// more audio queued ahead covers longer gaps, at the price of a little more latency. (Music
/// arriving late is not seen here: `render` sends silence then.)
fn stream<T: Transport>(
    job: Job<T>,
    ready: mpsc::SyncSender<Result<(), UsbAudioError>>,
    started: &AtomicBool,
) -> Option<UsbAudioError> {
    let Job { shared, control, alt, rate, plan, pacer, mut decoder, render, lead_in_frames, idle, lead_out_frames } = job;
    let priority = raise_priority();
    // (Held to the end of the stream; see perf_hint.rs for why.)
    let hint = crate::perf_hint::StreamingHint::for_this_thread();
    if !PRIORITY_LOGGED.swap(true, Ordering::Relaxed) {
        log::info!("USB audio thread: {priority}{}", if hint.is_some() { ", in a performance hint session" } else { "" });
    }
    let t = &shared.t;
    let ep = alt.endpoint;
    let mut feed =
        Feed { pacer, render, packets: plan.packets, frame_bytes: alt.frame_bytes(), lead_in_left: lead_in_frames, idle, draining: false };
    let mut out: Vec<IsoUrb> =
        (0..plan.max_urbs.max(plan.urbs)).map(|_| IsoUrb::new(ep.address, plan.packets, ep.max_packet_bytes)).collect();
    let mut fb: Vec<IsoUrb> = match alt.feedback.filter(|_| decoder.is_some()) {
        Some(f) => (0..plan.feedback_urbs).map(|_| IsoUrb::new(f.address, plan.feedback_packets, f.max_packet_bytes)).collect(),
        None => Vec::new(),
    };
    // OUT URBs in the queue: `out[..active]`; the rest wait for the queue to grow.
    let mut active = plan.urbs;
    // Frames of lead-out silence each OUT URB holds (0: music or lead-in).
    let mut silent = vec![0u32; out.len()];

    // Prime: the starting OUT URBs with audio (render gives silence until the music is there),
    // then the feedback URBs.
    let mut primed = Ok(());
    for u in &mut out[..active] {
        feed.fill(u, &control);
        if let Err(e) = submit(t, u) {
            primed = Err(e);
            break;
        }
    }
    if primed.is_ok() {
        for u in &mut fb {
            u.prepare_in(plan.feedback_packets);
            if let Err(e) = submit(t, u) {
                primed = Err(e);
                break;
            }
        }
    }
    if let Err(e) = primed {
        finish(&shared, &control, &alt, &mut out, &mut fb, Some(&e));
        let _ = ready.send(Err(e));
        return None;
    }
    started.store(true, Ordering::Release);
    let _ = ready.send(Ok(()));
    drop(ready);

    let mut fatal: Option<UsbAudioError> = None;
    let mut last_progress = Instant::now();
    let mut bad_urbs = 0u32;
    let mut pipe_stalls = 0u32;
    let mut seen = Seen::default();
    // Frames sent when the queue last grew (None: it hasn't yet). "Once per second" counts
    // in audio sent, which is the stream's own clock.
    let mut grown_at: Option<u64> = None;
    let mut drain: Option<Drain> = None;
    // When the last OUT URB was reaped (and so given new audio): see `dry` below.
    let mut last_out_reap: Option<Instant> = None;
    loop {
        if drain.is_none() && control.stop.load(Ordering::Acquire) {
            if lead_out_frames == 0 {
                break;
            }
            // Stopped: what is queued plays out, then the lead-out, then the stream ends.
            feed.draining = true;
            let queued = Duration::from_micros(u64::from(plan.queued_us_with(active)));
            let lead_out = Duration::from_micros(lead_out_frames * 1_000_000 / u64::from(rate.max(1)));
            drain = Some(Drain { frames: lead_out_frames, played: 0, deadline: Instant::now() + queued + lead_out + DRAIN_SLACK });
        }
        if let Some(d) = &drain
            && (d.played >= d.frames || Instant::now() >= d.deadline)
        {
            if d.played < d.frames {
                log::warn!("USB audio: the lead-out didn't finish in time ({} of {} frames)", d.played, d.frames);
            }
            break;
        }
        let p = match t.reap_urb(POLL_MS) {
            Ok(Some(p)) => p,
            Ok(None) => {
                if last_progress.elapsed() >= STALL {
                    fatal = Some(UsbAudioError::Stalled);
                    break;
                }
                continue;
            }
            Err(e) => {
                fatal = Some(e);
                break;
            }
        };
        last_progress = Instant::now();

        if let Some(i) = out.iter().position(|u| u.as_ptr() == p) {
            let u = &mut out[i];
            u.set_submitted(false);
            // The queue ran dry if this reap comes later than the audio queued at the last one
            // lasts: all of it has gone out, and the DAC heard a gap. (Counting URBs in flight
            // can't tell: the one reaped is no longer counted, so none is ever 0 here. Nor can
            // the status: an ISO_ASAP URB that finds the queue empty goes out at the next free
            // frame without an error.) A gap within `CLOSE_URBS` of that may have run it dry
            // too, as the last reap may itself have come late and the controller schedules a
            // URB some frames ahead: the queue grows then as well, but no underrun is counted.
            let now = t.now();
            let gap = last_out_reap.map(|at| now.duration_since(at));
            last_out_reap = Some(now);
            let queued_us = u64::from(plan.queued_us_with(active));
            let close_us = queued_us.saturating_sub(u64::from(plan.queued_us_with(CLOSE_URBS)));
            let dry = gap.is_some_and(|g| g >= Duration::from_micros(queued_us));
            let close = gap.is_some_and(|g| g >= Duration::from_micros(close_us));
            if let Some(d) = drain.as_mut()
                && silent[i] > 0
                && u.status() == 0
            {
                let fb = u64::from(alt.frame_bytes().max(1));
                d.played += u.packets().iter().filter(|p| p.status == 0).map(|p| u64::from(p.actual_length) / fb).sum::<u64>();
            }
            let status = -u.status();
            let mut late = dry || status == errno::EXDEV;
            let mut packet_errors = 0u64;
            for d in u.packets() {
                let s = -(d.status as i32);
                if s != 0 {
                    packet_errors += 1;
                    late |= s == errno::EXDEV;
                }
            }
            if packet_errors > 0 {
                control.packet_errors.fetch_add(packet_errors, Ordering::Relaxed);
                if !seen.packet {
                    seen.packet = true;
                    log::warn!("USB audio: {packet_errors} packets of a transfer failed");
                }
            }
            if late {
                control.underruns.fetch_add(1, Ordering::Relaxed);
                if !seen.late {
                    seen.late = true;
                    log::warn!("USB audio: underrun (the transfer queue ran dry or packets went out late)");
                }
            }
            match status {
                0 | errno::EXDEV => {
                    bad_urbs = 0;
                    pipe_stalls = 0;
                }
                errno::ENODEV => {
                    fatal = Some(UsbAudioError::DeviceGone);
                    break;
                }
                errno::ESHUTDOWN => {
                    fatal = Some(shared.shutdown_cause());
                    break;
                }
                s => {
                    control.urb_errors.fetch_add(1, Ordering::Relaxed);
                    bad_urbs += 1;
                    if !seen.urb {
                        seen.urb = true;
                        log::warn!("USB audio: a transfer failed with errno {s}");
                    }
                    if s == errno::EPIPE {
                        pipe_stalls += 1;
                        if pipe_stalls > MAX_PIPE_STALLS {
                            fatal = Some(UsbAudioError::Io { op: "the DAC's endpoint keeps stalling", errno: s });
                            break;
                        }
                        if let Err(e) = shared.note(t.clear_halt(ep.address))
                            && e == UsbAudioError::DeviceGone
                        {
                            fatal = Some(e);
                            break;
                        }
                    }
                    if bad_urbs >= BAD_URBS {
                        fatal = Some(UsbAudioError::Stalled);
                        break;
                    }
                }
            }
            silent[i] = feed.fill(u, &control) * u32::from(feed.draining);
            if let Err(e) = submit(t, u) {
                fatal = Some(e);
                break;
            }

            // The queue ran dry or went out late: queue more, if it may grow again yet.
            let sent = control.frames.load(Ordering::Relaxed);
            if (late || close) && drain.is_none() && active < out.len() && grown_at.is_none_or(|at| sent - at >= u64::from(rate)) {
                let to = (active + GROW_BY).min(out.len());
                for u in &mut out[active..to] {
                    feed.fill(u, &control);
                    if let Err(e) = submit(t, u) {
                        fatal = Some(e);
                        break;
                    }
                    active += 1;
                }
                if fatal.is_some() {
                    break;
                }
                grown_at = Some(control.frames.load(Ordering::Relaxed));
                let us = plan.queued_us_with(active);
                control.queued_us.store(us, Ordering::Relaxed);
                log::info!("USB audio: transfer queue grown to {active} URBs ({us} µs)");
            }
        } else if let Some(u) = fb.iter_mut().find(|u| u.as_ptr() == p) {
            u.set_submitted(false);
            let status = -u.status();
            if status == errno::ENODEV {
                fatal = Some(UsbAudioError::DeviceGone);
                break;
            }
            if status == errno::ESHUTDOWN {
                fatal = Some(shared.shutdown_cause());
                break;
            }
            if let Some(dec) = decoder.as_mut() {
                for i in 0..u.packets().len() {
                    if u.packets()[i].status != 0 {
                        continue;
                    }
                    if let Some(q16) = dec.push(u.in_packet(i)) {
                        feed.pacer.set_feedback(q16);
                        control.feedback_q16.store(q16, Ordering::Relaxed);
                    }
                }
            }
            u.prepare_in(plan.feedback_packets);
            match submit(t, u) {
                Ok(()) => {}
                Err(UsbAudioError::DeviceGone) => {
                    fatal = Some(UsbAudioError::DeviceGone);
                    break;
                }
                Err(e) => {
                    // Without feedback the stream goes on at the last rate the DAC asked for.
                    if !seen.feedback {
                        seen.feedback = true;
                        log::warn!("USB audio: feedback transfer failed: {e}");
                    }
                }
            }
        }
        // Anything else is a URB an earlier stream left behind (its memory was kept for it).
    }

    if let Some(e) = &fatal {
        log::warn!("USB audio: stream stopped: {e}");
    }
    finish(&shared, &control, &alt, &mut out, &mut fb, fatal.as_ref());
    let stats = (
        control.underruns.load(Ordering::Relaxed),
        control.packet_errors.load(Ordering::Relaxed),
        control.urb_errors.load(Ordering::Relaxed),
    );
    if stats != (0, 0, 0) {
        log::info!("USB audio: stream ended with {} underruns, {} packet errors, {} failed transfers", stats.0, stats.1, stats.2);
    }
    fatal
}

/// End a stream: cancel and reap every URB, put the interface back to alt 0 (the zero-bandwidth
/// setting every streaming interface has), and mark the device free for the next one.
/// A device that is gone skips alt 0; one whose stream was interrupted gets it (it is still
/// there) and its handle is marked stale.
fn finish<T: Transport>(
    shared: &Shared<T>,
    control: &StreamControl,
    alt: &StreamAlt,
    out: &mut [IsoUrb],
    fb: &mut [IsoUrb],
    error: Option<&UsbAudioError>,
) {
    let t = &shared.t;
    for u in out.iter().chain(fb.iter()).filter(|u| u.is_submitted()) {
        t.discard_urb(u.as_ptr());
    }
    let deadline = Instant::now() + DRAIN;
    while out.iter().chain(fb.iter()).any(|u| u.is_submitted()) && Instant::now() < deadline {
        match t.reap_urb(20) {
            Ok(Some(p)) => {
                if let Some(u) = out.iter_mut().chain(fb.iter_mut()).find(|u| u.as_ptr() == p) {
                    u.set_submitted(false);
                }
            }
            Ok(None) => {}
            // Gone: the kernel kills what's left and makes it reapable shortly.
            Err(_) => t.settle(5),
        }
    }
    let left = out.iter().chain(fb.iter()).filter(|u| u.is_submitted()).count();
    if left > 0 {
        log::warn!("USB audio: {left} transfers never came back; their memory is left to the kernel");
    }
    if error == Some(&UsbAudioError::Interrupted) {
        shared.stale.store(true, Ordering::Release);
    }
    if error.is_some() {
        // A stream that died may have left the DAC unlocked: the next one gets its lead-in
        // again, even at the same rate.
        *shared.last_stream.lock().unwrap_or_else(|p| p.into_inner()) = None;
    }
    if error == Some(&UsbAudioError::DeviceGone) {
        shared.gone.store(true, Ordering::Release);
    } else if !shared.gone.load(Ordering::Acquire)
        && let Err(e) = shared.set_interface(alt.interface, 0)
    {
        log::warn!("USB audio: back to alt 0: {e}");
    }
    shared.streaming.store(false, Ordering::Release);
    control.running.store(false, Ordering::Release);
}

/// The fake device, which [`super::volume`]'s tests use too.
#[cfg(test)]
pub(super) mod tests {
    use super::super::fixtures;
    use super::super::usbfs::iso_descs;
    use super::super::VolumeRange;
    use super::*;
    use std::collections::{HashSet, VecDeque};
    use std::sync::{Mutex, MutexGuard};

    #[derive(Debug, Clone, PartialEq, Eq)]
    pub(in crate::usb_audio) enum Ev {
        /// bmRequestType, bRequest, wValue, wIndex, OUT bytes.
        Control(u8, u8, u16, u16, Vec<u8>),
        Claim(u8),
        Release(u8),
        Attach(u8),
        SetAlt(u8, u8),
        ClearHalt(u8),
        Reset,
    }

    #[derive(Debug, Clone)]
    struct Clock {
        id: u8,
        rate: u32,
        ranges: Vec<FreqRange>,
        valid: bool,
    }

    /// A feature unit's volume control (both UAC versions: the request decides which answers).
    #[derive(Debug, Clone, Default)]
    pub(in crate::usb_audio) struct Unit {
        pub(in crate::usb_audio) id: u8,
        /// CUR of each channel that has a volume, (channel, raw); requests to others stall.
        pub(in crate::usb_audio) cur: Vec<(u8, i16)>,
        /// UAC 1.0 GET_MIN / GET_MAX / GET_RES answers; None stalls.
        pub(in crate::usb_audio) min: Option<i16>,
        pub(in crate::usb_audio) max: Option<i16>,
        pub(in crate::usb_audio) res: Option<i16>,
        /// The UAC 2.0 GET RANGE answer's subranges (the same for every channel).
        pub(in crate::usb_audio) ranges: Vec<VolumeRange>,
        /// Every volume request stalls.
        pub(in crate::usb_audio) stall: bool,
        /// SET CUR stalls.
        pub(in crate::usb_audio) refuse_set: bool,
    }

    impl Unit {
        /// A volume request (control selector 2) to this unit.
        fn request(&mut self, req: &ControlRequest, data: &mut [u8]) -> Result<usize, UsbAudioError> {
            let channel = req.value as u8;
            let cur = self.cur.iter().position(|c| c.0 == channel);
            if self.stall || cur.is_none() {
                return Err(STALL_ERR);
            }
            let cur = cur.unwrap();
            let some = |data: &mut [u8], v: Option<i16>| v.map_or(Err(STALL_ERR), |v| answer(data, &v.to_le_bytes()));
            match (req.request_type, req.request) {
                // GET CUR (UAC 2.0) / GET_CUR (UAC 1.0)
                (0xA1, 0x01 | 0x81) => answer(data, &self.cur[cur].1.to_le_bytes()),
                (0x21, 0x01) if self.refuse_set => Err(STALL_ERR),
                // SET CUR, both
                (0x21, 0x01) if req.out_bytes().len() == 2 => {
                    self.cur[cur].1 = i16::from_le_bytes([req.out_bytes()[0], req.out_bytes()[1]]);
                    Ok(0)
                }
                (0xA1, 0x82) => some(data, self.min),
                (0xA1, 0x83) => some(data, self.max),
                (0xA1, 0x84) => some(data, self.res),
                // GET RANGE
                (0xA1, 0x02) if !self.ranges.is_empty() => {
                    let mut b = (self.ranges.len() as u16).to_le_bytes().to_vec();
                    for r in &self.ranges {
                        b.extend(r.min.to_le_bytes());
                        b.extend(r.max.to_le_bytes());
                        b.extend(r.res.to_le_bytes());
                    }
                    answer(data, &b)
                }
                _ => Err(STALL_ERR),
            }
        }
    }

    /// A pretend DAC: answers class requests from a small model, records what was asked, and
    /// "plays" URBs the moment they are reaped.
    #[derive(Default)]
    pub(in crate::usb_audio) struct State {
        pub(in crate::usb_audio) events: Vec<Ev>,
        /// Feature units with a volume control.
        pub(in crate::usb_audio) units: Vec<Unit>,
        /// Control requests tried after the device went (not in `events`).
        pub(in crate::usb_audio) gone_controls: u32,
        clocks: Vec<Clock>,
        /// (selector id, pin)
        selectors: Vec<(u8, u8)>,
        /// After a rate SET, this many GETs still answer the old rate.
        lag: u32,
        lagging: u32,
        old_rate: u32,
        /// The clock ignores rate SETs.
        stuck: bool,
        /// Rate SETs stall.
        set_stalls: bool,
        /// After a rate SET, the clock reads invalid this many times.
        invalid_reads: u32,
        invalid_left: u32,
        uac1_rate: u32,
        uac1_get_stalls: bool,
        /// UAC 1.0 GETs answer this instead of what was set.
        uac1_reads: Option<u32>,
        busy: Vec<u8>,
        pending: VecDeque<usize>,
        discarded: HashSet<usize>,
        /// What every feedback packet carries.
        feedback: Vec<u8>,
        /// Lengths of the OUT packets played, in bytes.
        out_packets: Vec<u32>,
        /// The first MB of OUT data played.
        out_data: Vec<u8>,
        /// The last MB of OUT data played.
        out_tail: VecDeque<u8>,
        in_endpoints: HashSet<u8>,
        reaped: usize,
        /// Every n-th URB's first packet comes back late (-EXDEV).
        exdev_every: usize,
        /// The fake's clock ([`Transport::now`]): it starts here and moves on 125 µs with each
        /// OUT packet played, so a reap comes one URB after the last however slow the test runs.
        epoch: Option<Instant>,
        clock_us: u64,
        /// Every n-th OUT URB is reaped this much later on that clock: the reaping thread
        /// stalled, and the queue may have run dry with no error said.
        stall_every: usize,
        stall_us: u64,
        out_reaped: usize,
        gone_after: Option<usize>,
        pub(in crate::usb_audio) gone: bool,
        /// After this many URBs reaped, every URB completes with -ESHUTDOWN while the device
        /// stays and answers control requests: the host controller flushed the endpoints, as
        /// on system suspend.
        shutdown_after: Option<usize>,
        shutdown: bool,
        /// Every URB submitted so far, by address.
        urbs_seen: HashSet<usize>,
        /// For each OUT URB, when it was first submitted: OUT packets played by then.
        new_out_urbs: Vec<usize>,
        /// Nothing ever completes, not even discarded URBs.
        frozen: bool,
        /// The driver bound to each interface (none for those not here).
        pub(in crate::usb_audio) drivers: Vec<(u8, String)>,
        /// Reattaching the kernel driver to these says EBUSY (already bound).
        attach_busy: Vec<u8>,
        /// What vendor requests fail with; None: they go through.
        vendor_error: Option<UsbAudioError>,
    }

    #[derive(Clone, Default)]
    pub(in crate::usb_audio) struct Fake(Arc<Mutex<State>>);

    impl Fake {
        pub(in crate::usb_audio) fn with(f: impl FnOnce(&mut State)) -> Self {
            let fake = Self::default();
            f(&mut fake.st());
            fake
        }
        pub(in crate::usb_audio) fn st(&self) -> MutexGuard<'_, State> {
            self.0.lock().unwrap()
        }
        pub(in crate::usb_audio) fn events(&self) -> Vec<Ev> {
            self.st().events.clone()
        }
        pub(in crate::usb_audio) fn clear(&self) {
            self.st().events.clear();
        }
    }

    fn answer(data: &mut [u8], bytes: &[u8]) -> Result<usize, UsbAudioError> {
        let n = bytes.len().min(data.len());
        data[..n].copy_from_slice(&bytes[..n]);
        Ok(n)
    }

    pub(in crate::usb_audio) const STALL_ERR: UsbAudioError = UsbAudioError::Io { op: "control transfer", errno: errno::EPIPE };

    impl Transport for Fake {
        fn control(&self, req: &ControlRequest, data: &mut [u8], _timeout_ms: u32) -> Result<usize, UsbAudioError> {
            let mut s = self.st();
            if s.gone {
                s.gone_controls += 1;
                return Err(UsbAudioError::DeviceGone);
            }
            s.events.push(Ev::Control(req.request_type, req.request, req.value, req.index, req.out_bytes().to_vec()));
            let entity = (req.index >> 8) as u8;
            let control = (req.value >> 8) as u8;
            let to_interface = matches!(req.request_type, 0x21 | 0xA1);
            if let Some(u) = s.units.iter_mut().find(|u| u.id == entity).filter(|_| to_interface && control == 0x02) {
                return u.request(req, data);
            }
            let selector = s.selectors.iter().position(|x| x.0 == entity);
            let clock = s.clocks.iter().position(|c| c.id == entity);
            let le32 = |b: &[u8]| u32::from_le_bytes([b[0], b[1], b[2], *b.get(3).unwrap_or(&0)]);
            match (req.request_type, req.request, control) {
                (0x80, 0x08, _) => answer(data, &[1]),
                (0xA1, 0x01, 0x01) if selector.is_some() => answer(data, &[s.selectors[selector.unwrap()].1]),
                (0x21, 0x01, 0x01) if selector.is_some() => {
                    let i = selector.unwrap();
                    s.selectors[i].1 = req.out_bytes()[0];
                    Ok(0)
                }
                (0xA1, 0x01, 0x01) if clock.is_some() => {
                    let rate = if s.lagging > 0 {
                        s.lagging -= 1;
                        s.old_rate
                    } else {
                        s.clocks[clock.unwrap()].rate
                    };
                    answer(data, &rate.to_le_bytes())
                }
                (0x21, 0x01, 0x01) if clock.is_some() => {
                    if s.set_stalls {
                        return Err(STALL_ERR);
                    }
                    if !s.stuck {
                        let i = clock.unwrap();
                        s.old_rate = s.clocks[i].rate;
                        s.clocks[i].rate = le32(req.out_bytes());
                        s.lagging = s.lag;
                        s.invalid_left = s.invalid_reads;
                    }
                    Ok(0)
                }
                (0xA1, 0x02, 0x01) if clock.is_some() => {
                    let ranges = &s.clocks[clock.unwrap()].ranges;
                    let mut b = (ranges.len() as u16).to_le_bytes().to_vec();
                    for r in ranges {
                        b.extend(r.min.to_le_bytes());
                        b.extend(r.max.to_le_bytes());
                        b.extend(r.res.to_le_bytes());
                    }
                    answer(data, &b)
                }
                (0xA1, 0x01, 0x02) if clock.is_some() => {
                    let valid = s.clocks[clock.unwrap()].valid && s.invalid_left == 0;
                    s.invalid_left = s.invalid_left.saturating_sub(1);
                    answer(data, &[u8::from(valid)])
                }
                (0x22, 0x01, 0x01) => {
                    s.uac1_rate = le32(req.out_bytes());
                    Ok(0)
                }
                (0xA2, 0x81, 0x01) if s.uac1_get_stalls => Err(STALL_ERR),
                (0xA2, 0x81, 0x01) => answer(data, &s.uac1_reads.unwrap_or(s.uac1_rate).to_le_bytes()[..3]),
                // Vendor requests (a DSD mode switch): taken, unless told to stall.
                (0x40..=0x43, _, _) => s.vendor_error.clone().map_or(Ok(0), Err),
                _ => Err(STALL_ERR),
            }
        }

        fn claim_interface(&self, interface: u8) -> Result<(), UsbAudioError> {
            let mut s = self.st();
            if s.busy.contains(&interface) {
                return Err(UsbAudioError::Busy { interface });
            }
            s.events.push(Ev::Claim(interface));
            Ok(())
        }

        // (Recorded even when the device is gone: what matters is that they were tried.)
        fn release_interface(&self, interface: u8) -> Result<(), UsbAudioError> {
            let mut s = self.st();
            s.events.push(Ev::Release(interface));
            if s.gone { Err(UsbAudioError::DeviceGone) } else { Ok(()) }
        }

        fn attach_kernel_driver(&self, interface: u8) -> Result<(), UsbAudioError> {
            let mut s = self.st();
            s.events.push(Ev::Attach(interface));
            if s.gone {
                Err(UsbAudioError::DeviceGone)
            } else if s.attach_busy.contains(&interface) {
                Err(UsbAudioError::Io { op: "reattaching the kernel driver", errno: errno::EBUSY })
            } else {
                Ok(())
            }
        }

        fn kernel_driver(&self, interface: u8) -> Result<Option<String>, UsbAudioError> {
            let s = self.st();
            if s.gone {
                return Err(UsbAudioError::DeviceGone);
            }
            Ok(s.drivers.iter().find(|d| d.0 == interface).map(|d| d.1.clone()))
        }

        fn set_interface(&self, interface: u8, alt_setting: u8) -> Result<(), UsbAudioError> {
            let mut s = self.st();
            if s.gone {
                return Err(UsbAudioError::DeviceGone);
            }
            s.events.push(Ev::SetAlt(interface, alt_setting));
            Ok(())
        }

        fn clear_halt(&self, endpoint: u8) -> Result<(), UsbAudioError> {
            self.st().events.push(Ev::ClearHalt(endpoint));
            Ok(())
        }

        fn reset_device(&self) -> Result<(), UsbAudioError> {
            self.st().events.push(Ev::Reset);
            Ok(())
        }

        unsafe fn submit_urb(&self, urb: *mut Urb) -> Result<(), UsbAudioError> {
            let mut s = self.st();
            if s.gone {
                return Err(UsbAudioError::DeviceGone);
            }
            // SAFETY: the caller hands a valid URB (the trait's contract).
            if s.urbs_seen.insert(urb as usize) && unsafe { (*urb).endpoint } & 0x80 == 0 {
                let played = s.out_packets.len();
                s.new_out_urbs.push(played);
            }
            s.pending.push_back(urb as usize);
            Ok(())
        }

        fn discard_urb(&self, urb: *mut Urb) {
            let mut s = self.st();
            if !s.frozen {
                s.discarded.insert(urb as usize);
            }
        }

        fn reap_urb(&self, _timeout_ms: u32) -> Result<Option<*mut Urb>, UsbAudioError> {
            let mut s = self.st();
            if s.frozen {
                drop(s);
                std::thread::sleep(Duration::from_millis(1));
                return Ok(None);
            }
            if !s.gone && s.gone_after.is_some_and(|n| s.reaped >= n) {
                s.gone = true;
            }
            if !s.shutdown && s.shutdown_after.is_some_and(|n| s.reaped >= n) {
                s.shutdown = true;
            }
            let Some(p) = s.pending.pop_front() else {
                return if s.gone { Err(UsbAudioError::DeviceGone) } else { Ok(None) };
            };
            s.reaped += 1;
            let urb = p as *mut Urb;
            // SAFETY: the stream submitted it and leaves it alone until it is reaped, now, on
            // this same thread; we write what the kernel would.
            unsafe {
                let descs = iso_descs(urb);
                let killed = if s.gone || s.shutdown {
                    Some(errno::ESHUTDOWN)
                } else if s.discarded.remove(&p) {
                    Some(errno::ENOENT)
                } else {
                    None
                };
                if let Some(e) = killed {
                    (*urb).status = -e;
                    for d in descs.iter_mut() {
                        d.actual_length = 0;
                        d.status = (-e) as u32;
                    }
                    return Ok(Some(urb));
                }
                (*urb).status = 0;
                let buf = (*urb).buffer.cast::<u8>();
                let mut off = 0usize;
                if (*urb).endpoint & 0x80 != 0 {
                    s.in_endpoints.insert((*urb).endpoint);
                    let fb = s.feedback.clone();
                    for d in descs.iter_mut() {
                        let n = fb.len().min(d.length as usize);
                        std::ptr::copy_nonoverlapping(fb.as_ptr(), buf.add(off), n);
                        d.actual_length = n as u32;
                        d.status = 0;
                        off += d.length as usize;
                    }
                } else {
                    s.clock_us += 125 * descs.len() as u64;
                    s.out_reaped += 1;
                    if s.stall_every > 0 && s.out_reaped.is_multiple_of(s.stall_every) {
                        s.clock_us += s.stall_us;
                    }
                    let late = s.exdev_every > 0 && s.reaped.is_multiple_of(s.exdev_every);
                    for (i, d) in descs.iter_mut().enumerate() {
                        let len = d.length as usize;
                        s.out_packets.push(d.length);
                        let bytes = std::slice::from_raw_parts(buf.add(off), len);
                        if s.out_data.len() < 1 << 20 {
                            s.out_data.extend_from_slice(bytes);
                        }
                        let lost = late && i == 0;
                        // (The tail is what the DAC got: not a packet that went out late.)
                        if !lost {
                            s.out_tail.extend(bytes);
                            let over = s.out_tail.len().saturating_sub(1 << 20);
                            s.out_tail.drain(..over);
                        }
                        off += len;
                        d.actual_length = d.length;
                        d.status = if lost { (-errno::EXDEV) as u32 } else { 0 };
                    }
                }
            }
            Ok(Some(urb))
        }

        fn settle(&self, _ms: u32) {}

        fn now(&self) -> Instant {
            let mut s = self.st();
            let us = s.clock_us;
            *s.epoch.get_or_insert_with(Instant::now) + Duration::from_micros(us)
        }
    }

    const Q7_RATES: [u32; 10] = [44_100, 48_000, 88_200, 96_000, 176_400, 192_000, 352_800, 384_000, 705_600, 768_000];

    pub(in crate::usb_audio) fn exact(rates: &[u32]) -> Vec<FreqRange> {
        rates.iter().map(|&r| FreqRange { min: r, max: r, res: 0 }).collect()
    }

    /// The Q7 at 44.1 kHz; its feedback asks for `fb` (16.16 per microframe).
    pub(in crate::usb_audio) fn q7_fake(fb: u32) -> Fake {
        Fake::with(|s| {
            s.clocks = vec![Clock { id: 0x29, rate: 44_100, ranges: exact(&Q7_RATES), valid: true }];
            s.feedback = fb.to_le_bytes().to_vec();
        })
    }

    pub(in crate::usb_audio) fn open(fake: &Fake, raw: &[u8], speed: UsbSpeed) -> UsbDac<Fake> {
        UsbDac::with_transport(fake.clone(), raw, Some(speed)).unwrap()
    }

    pub(in crate::usb_audio) fn silence() -> Render {
        Box::new(|data, _, _| data.fill(0))
    }

    pub(in crate::usb_audio) type Errors = Arc<Mutex<Vec<UsbAudioError>>>;

    pub(in crate::usb_audio) fn errors() -> (Errors, OnError) {
        let errors = Errors::default();
        let e = errors.clone();
        (errors, Box::new(move |err| e.lock().unwrap().push(err)))
    }

    pub(in crate::usb_audio) fn want(rate: u32, source_bits: u32) -> Want {
        Want { rate, source_bits, dop: false }
    }

    fn wait_for(what: &str, cond: impl Fn() -> bool) {
        let t = Instant::now();
        while !cond() {
            assert!(t.elapsed() < Duration::from_secs(10), "timed out waiting for {what}");
            std::thread::sleep(Duration::from_millis(1));
        }
    }

    /// Requests matching (bmRequestType, bRequest, wValue, wIndex), with their OUT bytes.
    pub(in crate::usb_audio) fn requests(events: &[Ev], rt: u8, req: u8, value: u16, index: u16) -> Vec<Vec<u8>> {
        events
            .iter()
            .filter_map(|e| match e {
                Ev::Control(a, b, c, d, data) if (*a, *b, *c, *d) == (rt, req, value, index) => Some(data.clone()),
                _ => None,
            })
            .collect()
    }

    #[test]
    fn descriptor_only_answers() {
        let q7 = fixtures::q7_like();
        assert_eq!(audio_interfaces(&q7, 1), [0, 1], "the HID interface stays Android's");
        assert_eq!(audio_interfaces(&q7, 2), [] as [u8; 0]);
        assert_eq!(audio_interfaces(&fixtures::uac1_adaptive_dongle(), 1), [0, 1, 2]);

        let dev = parse(&q7).unwrap();
        assert_eq!(pick_function(&dev, Some(1)).unwrap().control_interface, 0);
        assert_eq!(pick_function(&dev, None).unwrap().control_interface, 0);
        let alts = &dev.functions[0].streams;

        // 97 frames per microframe: 776 kHz at most; a continuous range is cut there, a
        // stepped one at its last step below, rates above go.
        let r = |min, max, res| FreqRange { min, max, res };
        let ranges = [r(44_100, 44_100, 0), r(8_000, 1_000_000, 0), r(48_000, 1_536_000, 48_000), r(1_536_000, 1_536_000, 0)];
        assert_eq!(fit_ranges(&ranges, alts, UsbSpeed::High), [r(8_000, 776_000, 0), r(44_100, 44_100, 0), r(48_000, 768_000, 48_000)]);
        // At full speed a microframe's worth becomes a millisecond's: 97 kHz.
        assert_eq!(fit_ranges(&exact(&Q7_RATES), alts, UsbSpeed::Full), exact(&[44_100, 48_000, 88_200, 96_000]));

        // UAC 1.0: each alt's own rates, cut to its own packets.
        let dev = parse(&fixtures::uac1_async_24bit()).unwrap();
        assert_eq!(uac1_ranges(&dev.functions[0].streams, UsbSpeed::Full), [r(44_100, 44_100, 0), r(44_100, 96_000, 0), r(48_000, 48_000, 0), r(88_200, 88_200, 0), r(96_000, 96_000, 0)]);
    }

    /// The bus speed guessed from the endpoints when the kernel can't tell, each rule in turn,
    /// ahead of the class's usual speed.
    #[test]
    fn speed_guessed_from_the_endpoints() {
        // The Q7: a 4-byte feedback endpoint (16.16 per microframe), even if it said UAC 1.0.
        let mut f = parse(&fixtures::q7_like()).unwrap().functions[0].clone();
        assert_eq!(guess_speed(&f), UsbSpeed::High);
        f.uac = UacVersion::Uac1;
        assert_eq!(guess_speed(&f), UsbSpeed::High);
        // A 3-byte one (10.14 per frame): full speed, even for UAC 2.0.
        f.uac = UacVersion::Uac2;
        f.streams.iter_mut().filter_map(|a| a.feedback.as_mut()).for_each(|fb| fb.max_packet_bytes = 3);
        assert_eq!(guess_speed(&f), UsbSpeed::Full);
        // No feedback endpoint: the data endpoints. More than 1023 bytes: high speed.
        f.uac = UacVersion::Uac1;
        f.streams.iter_mut().for_each(|a| a.feedback = None);
        f.streams[0].endpoint.max_packet_bytes = 1024;
        assert_eq!(guess_speed(&f), UsbSpeed::High);
        // Polled less than every interval: high speed.
        f.streams.iter_mut().for_each(|a| a.endpoint.max_packet_bytes = 776);
        f.streams[1].endpoint.interval = 2;
        assert_eq!(guess_speed(&f), UsbSpeed::High);
        // Nothing telling: the class decides.
        f.streams.iter_mut().for_each(|a| a.endpoint.interval = 1);
        assert_eq!(guess_speed(&f), UsbSpeed::Full);
        f.uac = UacVersion::Uac2;
        assert_eq!(guess_speed(&f), UsbSpeed::High);

        // The fixtures as they are.
        let guess = |raw: Vec<u8>| guess_speed(&parse(&raw).unwrap().functions[0]);
        assert_eq!(guess(fixtures::uac1_async_24bit()), UsbSpeed::Full, "3-byte feedback");
        assert_eq!(guess(fixtures::uac1_adaptive_dongle()), UsbSpeed::Full, "UAC 1.0, nothing telling");
        assert_eq!(guess(fixtures::q7_real()), UsbSpeed::High);
    }

    /// 2 ms URBs: 16 microframe packets, 2 one-millisecond ones; 6 in flight, 12 ms queued,
    /// room for 12.
    #[test]
    fn ring_numbers() {
        let dev = parse(&fixtures::q7_like()).unwrap();
        let mut alt = dev.functions[0].streams[2].clone();
        let plan = ring_plan(&alt, UsbSpeed::High, true).unwrap();
        assert_eq!(plan, RingPlan { urbs: 6, max_urbs: 12, packets: 16, packet_us: 125, feedback_urbs: 2, feedback_packets: 2 });
        assert_eq!(plan.queued_us(), 12_000);
        assert_eq!(plan.queued_us_with(plan.max_urbs), 24_000);
        // 768 kHz, 32 bits: 6 × 16 × 776 bytes in flight.
        assert_eq!(plan.urbs * plan.packets * alt.endpoint.max_packet_bytes as usize, 74_496);
        assert_eq!(ring_plan(&alt, UsbSpeed::High, false).unwrap().feedback_urbs, 0);
        assert_eq!(ring_plan(&alt, UsbSpeed::Full, true).unwrap().packets, 2);
        alt.endpoint.interval = 4;
        assert_eq!(ring_plan(&alt, UsbSpeed::High, true).unwrap().packets, 2);
        alt.endpoint.interval = 0;
        assert_eq!(ring_plan(&alt, UsbSpeed::High, true), Err(UsbAudioError::BadInterval(0)));
    }

    /// Open takes the AudioControl and streaming interfaces; dropping gives them back and lets
    /// snd-usb-audio bind again, AudioControl first.
    #[test]
    fn open_takes_and_drop_gives_back() {
        let fake = q7_fake(0);
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        assert_eq!(fake.events(), [Ev::Control(0x80, 0x08, 0, 0, vec![]), Ev::Claim(0), Ev::Claim(1)]);
        assert_eq!((dac.device().vendor_id, dac.speed(), dac.is_connected()), (0x2972, UsbSpeed::High, true));
        fake.clear();
        drop(dac);
        assert_eq!(fake.events(), [Ev::Release(1), Ev::Release(0), Ev::Attach(0), Ev::Attach(1)]);

        // The microphone interface is taken too, so the driver lets go of the whole device.
        let fake = Fake::default();
        let dac = UsbDac::with_transport(fake.clone(), &fixtures::uac1_adaptive_dongle(), None).unwrap();
        assert_eq!(dac.speed(), UsbSpeed::Full, "guessed for UAC 1.0");
        assert_eq!(fake.events()[1..], [Ev::Claim(0), Ev::Claim(1), Ev::Claim(2)]);
    }

    /// A DAC left without a driver (the process that held it died) is given back to the
    /// kernel's driver, AudioControl first, every audio interface of it, with nothing claimed;
    /// streaming interfaces snd-usb-audio has already taken (EBUSY) don't stop it.
    #[test]
    fn an_orphaned_dac_is_given_back() {
        let fake = Fake::with(|s| s.attach_busy = vec![1]);
        assert_eq!(reattach_orphan(&fake, &fixtures::uac1_adaptive_dongle()), Ok(true));
        assert_eq!(fake.events()[1..], [Ev::Attach(0), Ev::Attach(1), Ev::Attach(2)]);
        assert!(!fake.events().iter().any(|e| matches!(e, Ev::Claim(_))));

        let fake = Fake::default();
        assert_eq!(reattach_orphan(&fake, &fixtures::q7_like()), Ok(true));
        assert_eq!(fake.events(), [Ev::Control(0x80, 0x08, 0, 0, vec![]), Ev::Attach(0), Ev::Attach(1)]);
    }

    /// A DAC with a driver on its AudioControl interface — the kernel's, or another program's
    /// claim (usbfs) — is left as it is.
    #[test]
    fn a_dac_with_a_driver_is_left_alone() {
        for driver in ["snd-usb-audio", "usbfs"] {
            let fake = Fake::with(|s| s.drivers = vec![(0, driver.to_string())]);
            assert_eq!(reattach_orphan(&fake, &fixtures::q7_like()), Ok(false));
            assert_eq!(fake.events(), [Ev::Control(0x80, 0x08, 0, 0, vec![])], "{driver}");
        }
    }

    /// Unplugged: an error, and nothing tried.
    #[test]
    fn an_unplugged_dac_is_not_given_back() {
        let fake = Fake::with(|s| s.gone = true);
        assert_eq!(reattach_orphan(&fake, &fixtures::q7_like()), Err(UsbAudioError::DeviceGone));
        assert_eq!(fake.events(), []);
        // Not a DAC at all: an error too.
        assert!(reattach_orphan(&Fake::default(), &fixtures::uac3_only()).is_err());
    }

    #[test]
    fn busy_interface() {
        let fake = Fake::with(|s| s.busy = vec![1]);
        let r = UsbDac::with_transport(fake.clone(), &fixtures::q7_like(), Some(UsbSpeed::High));
        assert_eq!(r.err(), Some(UsbAudioError::Busy { interface: 1 }));
        // Interface 0 was taken and is given back; the kernel driver may bind to both again.
        assert_eq!(fake.events()[1..], [Ev::Claim(0), Ev::Release(0), Ev::Attach(0), Ev::Attach(1)]);
    }

    #[test]
    fn rates_and_dop() {
        let fake = q7_fake(0);
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        fake.clear();
        assert_eq!(dac.rates().unwrap(), exact(&Q7_RATES));
        // Two-step GET RANGE on clock 0x29: the count, then all 10 subranges.
        assert_eq!(requests(&fake.events(), 0xA1, 0x02, 0x0100, 0x2900).len(), 2);
        assert_eq!(dac.rates().unwrap().len(), 10);
        assert_eq!(fake.events().len(), 2, "asked once");
        assert!(dac.supports_dop(2_822_400).unwrap());
        assert!(dac.supports_dop(11_289_600).unwrap());
        assert!(!dac.supports_dop(22_579_200).unwrap(), "1411.2 kHz is past the clock and the packets");
        assert!(!dac.supports_dop(2_822_401).unwrap());

        // The 16-bit dongle has no alt for DoP, and its rates come from its descriptors alone.
        let fake = Fake::default();
        let dac = open(&fake, &fixtures::uac1_adaptive_dongle(), UsbSpeed::Full);
        fake.clear();
        assert_eq!(dac.rates().unwrap(), exact(&[44_100, 48_000]));
        assert!(!dac.supports_dop(768_000).unwrap());
        assert!(fake.events().is_empty());
    }

    /// The whole UAC 2.0 start, then streaming that follows the DAC's feedback.
    #[test]
    fn q7_plays_at_the_rate_the_dac_asks_for() {
        // The DAC's clock runs 0.1 % fast: 12.012 frames per microframe at 96 kHz.
        let fb = (12.0 * 1.001 * 65_536.0f64).round() as u32;
        let fake = q7_fake(fb);
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        fake.clear();
        let rendered = Arc::new(AtomicU64::new(0));
        let r = rendered.clone();
        let render: Render = Box::new(move |data, frames, _| {
            assert_eq!(data.len(), frames * 8);
            for (i, b) in data.iter_mut().enumerate() {
                *b = i as u8 | 1;
            }
            r.fetch_add(frames as u64, Ordering::Relaxed);
        });
        let (errs, on_error) = errors();
        assert_eq!(dac.out_format(want(96_000, 24)), Ok(OutFormat::I32 { bits: 32 }));
        let stream = dac.start(want(96_000, 24), render, on_error).unwrap();

        let ev = fake.events();
        let setup: Vec<Ev> = ev.iter().take_while(|e| !matches!(e, Ev::SetAlt(1, 3))).cloned().collect();
        assert_eq!(
            setup,
            [
                Ev::SetAlt(1, 0),
                Ev::Control(0xA1, 0x02, 0x0100, 0x2900, vec![]),
                Ev::Control(0xA1, 0x02, 0x0100, 0x2900, vec![]),
                Ev::Control(0xA1, 0x01, 0x0100, 0x2900, vec![]),
                Ev::Control(0x21, 0x01, 0x0100, 0x2900, 96_000u32.to_le_bytes().to_vec()),
                Ev::Control(0xA1, 0x01, 0x0100, 0x2900, vec![]),
                Ev::Control(0xA1, 0x01, 0x0200, 0x2900, vec![]),
            ]
        );
        assert!(ev.contains(&Ev::SetAlt(1, 3)), "the 32-bit alt, selected last");
        let info = stream.info().clone();
        assert_eq!((info.rate, info.alt_setting, info.bit_resolution, info.subslot_bytes, info.channels), (96_000, 3, 32, 4, 2));
        assert_eq!((info.feedback, info.urbs, info.packets_per_urb, info.queued_us), (Feedback::Explicit, 6, 16, 12_000));
        assert_eq!(stream.out_format(), Some(OutFormat::I32 { bits: 32 }));
        assert_eq!(dac.start(want(96_000, 24), silence(), errors().1).err(), Some(UsbAudioError::AlreadyStreaming));

        wait_for("4000 packets", || fake.st().out_packets.len() >= 4000);
        let stats = stream.stats();
        drop(stream);
        let s = fake.st();
        assert!(s.in_endpoints.contains(&0x81), "feedback endpoint polled");
        assert!(s.out_packets.iter().all(|&b| b % 8 == 0 && b <= 776));
        // Before the first feedback: exactly 12 frames per packet.
        assert!(s.out_packets[..96].iter().all(|&b| b == 96));
        // After it: the DAC's rate, to within a frame.
        let frames: u32 = s.out_packets[200..3800].iter().map(|b| b / 8).sum();
        let want_frames = 3600.0 * f64::from(fb) / 65_536.0;
        assert!((f64::from(frames) - want_frames).abs() <= 2.0, "{frames} vs {want_frames}");
        // What was rendered is what went out, byte for byte, from the first packet.
        assert_eq!(&s.out_data[..8], &[1, 1, 3, 3, 5, 5, 7, 7]);
        assert!((stats.feedback_hz.unwrap() - 96_096.0).abs() < 1.0, "{:?}", stats.feedback_hz);
        assert_eq!((stats.underruns, stats.packet_errors, stats.urb_errors), (0, 0, 0));
        assert!(stats.frames >= 3800 * 12 && stats.frames <= rendered.load(Ordering::Relaxed));
        // Stopping put the interface back to alt 0.
        assert_eq!(s.events.last(), Some(&Ev::SetAlt(1, 0)));
        drop(s);
        assert!(errs.lock().unwrap().is_empty());

        // Next track, same rate: the clock already runs at it, nothing is set.
        fake.clear();
        let stream = dac.start(want(96_000, 16), silence(), errors().1).unwrap();
        assert!(requests(&fake.events(), 0x21, 0x01, 0x0100, 0x2900).is_empty());
        drop(stream);
        // The DAC dropped while its stream plays: given back when the stream ends.
        let stream = dac.start(want(44_100, 16), silence(), errors().1).unwrap();
        drop(dac);
        assert!(!fake.events().contains(&Ev::Release(0)));
        drop(stream);
        assert!(fake.events().ends_with(&[Ev::SetAlt(1, 0), Ev::Release(1), Ev::Release(0), Ev::Attach(0), Ev::Attach(1)]));
    }

    /// The FiiO Q7's real descriptors: a one-pin clock selector in front of the source, alt 1
    /// for 32-bit PCM, alt 2 for 16-bit, alt 3 RAW_DATA (never chosen for PCM or DoP).
    #[test]
    fn q7_real_descriptors() {
        let raw = fixtures::q7_real();
        assert_eq!(audio_interfaces(&raw, 1), [0, 1], "DFU and HID stay Android's");
        let fake = q7_fake(0);
        let dac = open(&fake, &raw, UsbSpeed::High);
        fake.clear();
        assert_eq!(dac.rates().unwrap(), exact(&Q7_RATES));
        // The selector has one pin: nothing asks it which, the range comes from the source.
        assert!(fake.events().iter().all(|e| !matches!(e, Ev::Control(_, _, _, 0x2800, _))));
        let dop: Vec<u32> = [1, 2, 4, 8].iter().map(|m| 2_822_400 * m).filter(|&r| dac.supports_dop(r).unwrap()).collect();
        assert_eq!(dop, [2_822_400, 5_644_800, 11_289_600], "DSD64 to DSD256 as DoP (705.6 kHz)");

        let stream = dac.start(want(96_000, 24), silence(), errors().1).unwrap();
        let info = stream.info().clone();
        assert_eq!((info.rate, info.alt_setting, info.bit_resolution, info.subslot_bytes), (96_000, 1, 32, 4));
        assert_eq!(stream.out_format(), Some(OutFormat::I32 { bits: 32 }));
        drop(stream);
        let stream = dac.start(Want { rate: 705_600, source_bits: 24, dop: true }, silence(), errors().1).unwrap();
        assert_eq!((stream.info().rate, stream.info().alt_setting), (705_600, 1));
        drop(stream);
        // 16-bit tracks go out in the widest alt too, left-justified (as on the device).
        let stream = dac.start(want(44_100, 16), silence(), errors().1).unwrap();
        assert_eq!((stream.info().alt_setting, stream.out_format()), (1, Some(OutFormat::I32 { bits: 32 })));
        drop(stream);
    }

    #[test]
    fn rate_read_back() {
        // Answers the old rate twice, then the new one: retried, accepted.
        let fake = q7_fake(0);
        fake.st().lag = 2;
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        fake.clear();
        drop(dac.start(want(192_000, 24), silence(), errors().1).unwrap());
        assert_eq!(requests(&fake.events(), 0xA1, 0x01, 0x0100, 0x2900).len(), 4, "before, 2 stale, right");

        // Never changes: refused with what it runs at, and the device is free for another try.
        let fake = q7_fake(0);
        fake.st().stuck = true;
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        let r = dac.start(want(192_000, 24), silence(), errors().1);
        assert_eq!(r.err(), Some(UsbAudioError::RateNotAccepted { rate: 192_000, got: Some(44_100) }));
        assert_eq!(fake.events().last(), Some(&Ev::SetAlt(1, 0)));
        assert!(dac.start(want(44_100, 24), silence(), errors().1).is_ok());

        // A SET that stalls: refused with no rate (the one read before proves nothing), so it
        // isn't taken for what the clock runs at.
        let fake = q7_fake(0);
        fake.st().set_stalls = true;
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        let r = dac.start(want(192_000, 24), silence(), errors().1);
        assert_eq!(r.err(), Some(UsbAudioError::RateNotAccepted { rate: 192_000, got: None }));

        // A rate the clock doesn't list.
        let fake = q7_fake(0);
        fake.st().clocks[0].ranges = exact(&[44_100, 48_000]);
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        assert_eq!(dac.start(want(96_000, 24), silence(), errors().1).err(), Some(UsbAudioError::RateUnsupported { rate: 96_000 }));
        // One no packet can carry.
        assert_eq!(
            dac.start(want(1_536_000, 24), silence(), errors().1).err(),
            Some(UsbAudioError::NoAlt { rate: 1_536_000, dop: false })
        );

        // A clock that takes a while to lock is waited for; one that never does is refused.
        let fake = q7_fake(0);
        fake.st().invalid_reads = 3;
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        assert!(dac.start(want(96_000, 24), silence(), errors().1).is_ok());
        let fake = q7_fake(0);
        fake.st().invalid_reads = 1000;
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        assert_eq!(dac.start(want(96_000, 24), silence(), errors().1).err(), Some(UsbAudioError::RateNotAccepted { rate: 96_000, got: None }));
    }

    /// A 44.1 kHz-family clock and a 48 kHz-family clock behind a selector: the selector is
    /// switched only when the selected clock can't run the rate.
    #[test]
    fn clock_selector() {
        let fake = Fake::with(|s| {
            s.clocks = vec![
                Clock { id: 0x10, rate: 44_100, ranges: exact(&[44_100, 88_200, 176_400]), valid: true },
                Clock { id: 0x11, rate: 48_000, ranges: exact(&[48_000, 96_000, 192_000]), valid: true },
            ];
            s.selectors = vec![(0x12, 1)];
            s.feedback = (6u32 << 16).to_le_bytes().to_vec();
        });
        let dac = open(&fake, &fixtures::uac2_clock_selector(), UsbSpeed::High);
        assert_eq!(dac.rates().unwrap(), exact(&[44_100, 48_000, 88_200, 96_000, 176_400, 192_000]));

        fake.clear();
        drop(dac.start(want(88_200, 24), silence(), errors().1).unwrap());
        assert!(requests(&fake.events(), 0x21, 0x01, 0x0100, 0x1200).is_empty(), "pin 1 already runs 88.2 kHz");
        assert_eq!(requests(&fake.events(), 0x21, 0x01, 0x0100, 0x1000), [88_200u32.to_le_bytes().to_vec()]);

        fake.clear();
        let stream = dac.start(want(96_000, 24), silence(), errors().1).unwrap();
        assert_eq!(requests(&fake.events(), 0x21, 0x01, 0x0100, 0x1200), [vec![2]]);
        assert_eq!(requests(&fake.events(), 0x21, 0x01, 0x0100, 0x1100), [96_000u32.to_le_bytes().to_vec()]);
        assert_eq!(fake.st().selectors[0].1, 2);
        // Alt 1: 24 bits in 3 bytes.
        assert_eq!((stream.info().alt_setting, stream.out_format()), (1, Some(OutFormat::I24Packed)));
        drop(stream);

        // Back to 44.1 kHz: back to pin 1.
        fake.clear();
        drop(dac.start(want(44_100, 16), silence(), errors().1).unwrap());
        assert_eq!(requests(&fake.events(), 0x21, 0x01, 0x0100, 0x1200), [vec![1]]);
        assert_eq!(dac.start(want(64_000, 16), silence(), errors().1).err(), Some(UsbAudioError::RateUnsupported { rate: 64_000 }));
    }

    /// UAC 1.0, full speed, adaptive: the alt goes first, then the rate on the endpoint; a
    /// GET that stalls is tolerated; the nominal rate goes out exactly.
    #[test]
    fn uac1_dongle() {
        let fake = Fake::with(|s| s.uac1_get_stalls = true);
        let dac = open(&fake, &fixtures::uac1_adaptive_dongle(), UsbSpeed::Full);
        fake.clear();
        assert_eq!(dac.out_format(want(44_100, 16)), Ok(OutFormat::I16));
        assert_eq!(dac.out_format(want(96_000, 16)), Err(UsbAudioError::NoAlt { rate: 96_000, dop: false }));
        let stream = dac.start(want(44_100, 16), silence(), errors().1).unwrap();
        assert_eq!(
            fake.events(),
            [
                Ev::SetAlt(1, 0),
                Ev::SetAlt(1, 1),
                Ev::Control(0x22, 0x01, 0x0100, 0x0001, vec![0x44, 0xAC, 0x00]),
                Ev::Control(0xA2, 0x81, 0x0100, 0x0001, vec![]),
            ]
        );
        let info = stream.info().clone();
        assert_eq!((info.feedback, info.packets_per_urb, info.queued_us, info.bit_resolution), (Feedback::None, 2, 12_000, 16));
        assert_eq!(stream.out_format(), Some(OutFormat::I16));
        wait_for("2000 packets", || fake.st().out_packets.len() >= 2000);
        drop(stream);
        let s = fake.st();
        assert!(s.in_endpoints.is_empty());
        // 44.1 frames per millisecond: 44 × 9 then 45, exactly 44 100 frames a second.
        let frames: u32 = s.out_packets[..1000].iter().map(|b| b / 4).sum();
        assert_eq!(frames, 44_100);
        assert_eq!(s.uac1_rate, 44_100);
        drop(s);

        // A device that reads back another rate is refused; one that reads back 0 is trusted.
        let fake = Fake::with(|s| s.uac1_reads = Some(44_100));
        let dac = open(&fake, &fixtures::uac1_adaptive_dongle(), UsbSpeed::Full);
        assert_eq!(dac.start(want(48_000, 16), silence(), errors().1).err(), Some(UsbAudioError::RateNotAccepted { rate: 48_000, got: Some(44_100) }));
        fake.st().uac1_reads = Some(0);
        assert!(dac.start(want(48_000, 16), silence(), errors().1).is_ok());
        assert_eq!(dac.start(want(96_000, 16), silence(), errors().1).err(), Some(UsbAudioError::NoAlt { rate: 96_000, dop: false }));
    }

    /// UAC 1.0 full-speed feedback is 10.14 in 3 bytes.
    #[test]
    fn uac1_feedback() {
        let fb = (44.1 * 1.0005 * 16_384.0f64).round() as u32;
        let fake = Fake::with(|s| s.feedback = fb.to_le_bytes()[..3].to_vec());
        let dac = open(&fake, &fixtures::uac1_async_24bit(), UsbSpeed::Full);
        let stream = dac.start(want(44_100, 24), silence(), errors().1).unwrap();
        assert_eq!((stream.info().feedback, stream.out_format()), (Feedback::Explicit, Some(OutFormat::I24Packed)));
        wait_for("feedback", || stream.stats().feedback_hz.is_some());
        let hz = stream.stats().feedback_hz.unwrap();
        assert!((hz - 44_122.05).abs() < 0.1, "{hz}");
    }

    /// An asynchronous DAC without a feedback endpoint (implicit feedback) isn't played at the
    /// nominal rate, which would drift against its clock and click: its rates are refused, so
    /// the app plays through Android instead, and nothing is sent to it.
    #[test]
    fn implicit_feedback_is_refused() {
        let mut raw = fixtures::q7_like();
        // Make every feedback endpoint an interrupt endpoint: no longer a feedback endpoint.
        let mut at = 0;
        while let Some(i) = raw[at..].windows(4).position(|w| w == [7, 0x05, 0x81, 0x11]) {
            raw[at + i + 3] = 0x03;
            at += i + 4;
        }
        let fake = q7_fake(0);
        let dac = open(&fake, &raw, UsbSpeed::High);
        fake.clear();
        assert_eq!(dac.rates(), Err(UsbAudioError::ImplicitFeedback));
        assert_eq!(dac.out_format(want(48_000, 24)), Err(UsbAudioError::ImplicitFeedback));
        assert!(!dac.supports_dop(2_822_400).unwrap());
        assert_eq!(dac.start(want(48_000, 24), silence(), errors().1).err(), Some(UsbAudioError::ImplicitFeedback));
        assert!(fake.events().is_empty(), "nothing asked of the DAC");
        assert!(fake.st().out_packets.is_empty());
        assert!(fit_ranges(&exact(&Q7_RATES), &dac.function().streams, UsbSpeed::High).is_empty());
        // The handle is still good (to give the DAC back).
        assert!(dac.is_connected());
        assert_eq!(
            UsbAudioError::ImplicitFeedback.to_string(),
            "the DAC needs implicit feedback, which this driver doesn't do yet"
        );
    }

    /// The alt setting told before a stream starts is the one it takes: what is set on its path
    /// beforehand (the DAC's own volume) is set on the right one.
    #[test]
    fn the_alt_is_known_before_the_stream() {
        let fake = q7_fake(0);
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        for w in [want(48_000, 16), want(48_000, 24), want(96_000, 32), Want { rate: 176_400, source_bits: 24, dop: true }] {
            let before = dac.alt_for(w).unwrap();
            let stream = dac.start(w, silence(), errors().1).unwrap();
            assert_eq!(before, (stream.info().interface, stream.info().alt_setting), "{w:?}");
        }
    }

    /// A stream that starts on a new rate, alt setting or DoP gets a lead-in of silence while
    /// the DAC locks, whole transfers of `Fill::Idle` before any music; one that runs the
    /// same as the stream before it on this DAC gets none.
    #[test]
    fn lead_in_when_the_dac_locks_anew() {
        // (No feedback value: the nominal pacing, so the URB sizes are known.)
        let fake = q7_fake(0);
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        let calls: Arc<Mutex<Vec<(Fill, usize)>>> = Arc::default();
        let recording = || -> Render {
            let calls = calls.clone();
            Box::new(move |data, frames, fill| {
                data.fill(0);
                calls.lock().unwrap().push((fill, frames));
            })
        };
        // Plays until some music went out; returns the lead-in frames it was given, and the
        // frames rendered as idle before the first music (none after).
        let play = |w: Want| -> (u64, usize) {
            calls.lock().unwrap().clear();
            let stream = dac.start(w, recording(), errors().1).unwrap();
            wait_for("music", || calls.lock().unwrap().iter().filter(|c| c.0 == Fill::Audio).count() >= 20);
            let lead_in = stream.info().lead_in_frames;
            drop(stream);
            let calls = calls.lock().unwrap();
            let first_audio = calls.iter().position(|c| c.0 == Fill::Audio).unwrap();
            assert!(calls[first_audio..].iter().all(|c| c.0 == Fill::Audio), "idle after music");
            (lead_in, calls[..first_audio].iter().map(|c| c.1).sum())
        };
        // 300 ms at 48 kHz, in whole URBs of 96 frames: 150 of them, exactly.
        assert_eq!(play(want(48_000, 24)), (14_400, 14_400));
        assert_eq!(play(want(48_000, 16)), (0, 0), "same rate and alt: no lead-in");
        // Another rate: 300 ms at 96 kHz.
        assert_eq!(play(want(96_000, 24)), (28_800, 28_800));
        // DoP at the same carrier rate: the DAC switches to DSD.
        assert_eq!(play(Want { rate: 96_000, source_bits: 24, dop: true }), (28_800, 28_800));
        // A rate the pacing doesn't split evenly (URBs of 88 or 89 frames): rounded up to whole
        // URBs, never short.
        let (lead_in, idle) = play(want(44_100, 24));
        assert_eq!(lead_in, 13_230);
        assert!(idle as u64 >= lead_in && (idle as u64) < lead_in + 89, "{idle}");
        // A failed start forgets what the DAC runs: the next stream gets a lead-in again.
        fake.st().stuck = true;
        assert!(dac.start(want(96_000, 24), silence(), errors().1).is_err());
        fake.st().stuck = false;
        assert_eq!(play(want(44_100, 24)).0, 13_230);
    }

    /// Underruns grow the transfer queue: two URBs at a time, at most once per second of
    /// audio, up to the twelve allocated; what is queued shows in the stats.
    #[test]
    fn the_queue_grows_after_underruns() {
        let fake = q7_fake(6 << 16);
        fake.st().exdev_every = 7;
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        let stream = dac.start(want(48_000, 24), silence(), errors().1).unwrap();
        assert_eq!(stream.info().queued_us, 12_000);
        wait_for("the queue at its largest", || stream.stats().queued_us == 24_000);
        // Long after: no further.
        let frames = stream.stats().frames;
        wait_for("3 s more audio", || stream.stats().frames > frames + 3 * 48_000);
        assert!(stream.is_running());
        assert_eq!(stream.stats().queued_us, 24_000);
        assert_eq!(stream.info().queued_us, 12_000, "the info keeps the start");
        drop(stream);
        let s = fake.st();
        // When each OUT URB first went out, in packets played by then.
        let new = &s.new_out_urbs;
        assert_eq!(new.len(), 12, "{new:?}");
        assert!(new[..6].iter().all(|&p| p == 0), "6 at the start: {new:?}");
        for pair in new[6..].chunks(2) {
            assert_eq!(pair[0], pair[1], "two at a time: {new:?}");
        }
        // A second of audio between growths: 500 URBs of 16 packets at 48 kHz.
        for w in new[6..].chunks(2).collect::<Vec<_>>().windows(2) {
            assert!(w[1][0] - w[0][0] >= 500 * 16, "{new:?}");
        }
        drop(s);
        // A clean stream never grows.
        fake.st().exdev_every = 0;
        let stream = dac.start(want(48_000, 24), silence(), errors().1).unwrap();
        let frames = stream.stats().frames;
        wait_for("2 s of audio", || stream.stats().frames > frames + 2 * 48_000);
        assert_eq!((stream.stats().queued_us, stream.stats().underruns), (12_000, 0));
    }

    /// A queue that runs dry with no error said (the reaping thread stalled longer than the
    /// audio queued: ISO_ASAP URBs then go out at the next free frame) counts as an underrun
    /// and grows the queue too; a stall that comes close grows it only; a short one does
    /// neither.
    #[test]
    fn a_stall_longer_than_the_queue_grows_it() {
        let fake = q7_fake(6 << 16);
        fake.st().stall_every = 50;
        // Reaped 2 + 5 ms after the last: 7 of the 12 ms queued, short of the 8 that is close.
        fake.st().stall_us = 5_000;
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        let stream = dac.start(want(48_000, 24), silence(), errors().1).unwrap();
        let frames = stream.stats().frames;
        wait_for("2 s of audio", || stream.stats().frames > frames + 2 * 48_000);
        assert_eq!((stream.stats().queued_us, stream.stats().underruns), (12_000, 0));
        drop(stream);
        // 11 of 12 ms: close to dry, which grows the queue (but counts no underrun) until
        // 11 ms is no longer close.
        fake.st().stall_us = 9_000;
        let stream = dac.start(want(48_000, 24), silence(), errors().1).unwrap();
        wait_for("a larger queue", || stream.stats().queued_us == 16_000);
        let frames = stream.stats().frames;
        wait_for("2 s more audio", || stream.stats().frames > frames + 2 * 48_000);
        assert_eq!((stream.stats().queued_us, stream.stats().underruns), (16_000, 0));
        drop(stream);
        // 32 ms: more than even the largest queue.
        fake.st().stall_us = 30_000;
        let stream = dac.start(want(48_000, 24), silence(), errors().1).unwrap();
        wait_for("underruns", || stream.stats().underruns >= 3);
        wait_for("the queue at its largest", || stream.stats().queued_us == 24_000);
        assert_eq!(stream.stats().packet_errors, 0, "nothing came back with an error");
    }

    /// Late packets are counted as underruns and the stream goes on; a render that doesn't
    /// fill its bytes sends zeros, not stale audio.
    #[test]
    fn underruns_and_zero_fill() {
        let fake = q7_fake(0);
        fake.st().exdev_every = 7;
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        let render: Render = Box::new(|data, _, _| {
            let half = data.len() / 2;
            data[..half].fill(0xAB);
        });
        let stream = dac.start(want(48_000, 24), render, errors().1).unwrap();
        wait_for("underruns", || stream.stats().underruns >= 3);
        let frames = stream.stats().frames;
        wait_for("more audio", || stream.stats().frames > frames + 1000);
        assert!(stream.is_running());
        let stats = stream.stats();
        assert!(stats.packet_errors >= 3 && stats.urb_errors == 0);
        drop(stream);
        let s = fake.st();
        // First URB: 16 packets of 48 bytes, the first half rendered, the rest silence.
        let urb = &s.out_data[..16 * 48];
        assert!(urb[..384].iter().all(|&b| b == 0xAB) && urb[384..].iter().all(|&b| b == 0));
    }

    /// Unplugged mid-stream (URBs killed with ESHUTDOWN, and the device no longer answers):
    /// on_error once with DeviceGone, the thread ends by itself, no alt setting is sent to the
    /// device, and the DAC refuses new streams. Dropping it still tries to give it back, in
    /// case it wasn't really gone (those calls just fail on a device that is).
    #[test]
    fn device_gone() {
        let fake = q7_fake(6 << 16);
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        fake.st().gone_after = Some(100);
        let (errs, on_error) = errors();
        let stream = dac.start(want(48_000, 24), silence(), on_error).unwrap();
        wait_for("the stream to end", || !stream.is_running());
        // (`is_running` goes false a moment before on_error is called.)
        wait_for("on_error", || !errs.lock().unwrap().is_empty());
        assert_eq!(*errs.lock().unwrap(), [UsbAudioError::DeviceGone]);
        assert!(!dac.is_connected());
        assert_eq!(fake.events().last(), Some(&Ev::SetAlt(1, 3)), "nothing reached it after the start");
        let t = Instant::now();
        drop(stream);
        assert!(t.elapsed() < Duration::from_millis(500));
        assert_eq!(dac.start(want(48_000, 24), silence(), errors().1).err(), Some(UsbAudioError::DeviceGone));
        assert_eq!(dac.rates().err(), Some(UsbAudioError::DeviceGone));
        fake.clear();
        drop(dac);
        assert_eq!(fake.events(), [Ev::Release(1), Ev::Release(0), Ev::Attach(0), Ev::Attach(1)]);
        assert_eq!(errs.lock().unwrap().len(), 1);
    }

    /// Transfers shut down while the device stays (the phone suspended, and the host controller
    /// flushed the endpoints): not "unplugged" but Interrupted, found out by asking the device
    /// something. The interface goes back to alt 0, the handle is not used again, and dropping
    /// it gives the DAC back to Android as usual.
    #[test]
    fn interrupted_by_suspend() {
        let fake = q7_fake(6 << 16);
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        let (errs, on_error) = errors();
        let stream = dac.start(want(48_000, 24), silence(), on_error).unwrap();
        fake.clear();
        let reaped = fake.st().reaped;
        fake.st().shutdown_after = Some(reaped + 100);
        wait_for("the stream to end", || !stream.is_running());
        // (`is_running` goes false a moment before on_error is called.)
        wait_for("on_error", || !errs.lock().unwrap().is_empty());
        assert_eq!(*errs.lock().unwrap(), [UsbAudioError::Interrupted]);
        assert_eq!(fake.events(), [Ev::Control(0x80, 0x08, 0, 0, vec![]), Ev::SetAlt(1, 0)], "asked, then back to alt 0");
        assert!(!dac.is_connected(), "the handle has to be reopened");
        drop(stream);
        assert_eq!(dac.start(want(48_000, 24), silence(), errors().1).err(), Some(UsbAudioError::Interrupted));
        fake.clear();
        drop(dac);
        assert_eq!(fake.events(), [Ev::Release(1), Ev::Release(0), Ev::Attach(0), Ev::Attach(1)]);
        assert_eq!(errs.lock().unwrap().len(), 1);
        assert_eq!(UsbAudioError::Interrupted.to_string(), "the USB connection to the DAC was interrupted");
    }

    /// A render that panics doesn't leave the DAC "already streaming": the stream ends, the
    /// interface goes back to alt 0, on_error hears of it, and the next stream starts. One
    /// that panics before the stream got going fails `start` instead.
    #[test]
    fn a_panic_in_render_frees_the_dac() {
        let fake = q7_fake(6 << 16);
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        let panics_after = |n: u32| -> Render {
            let mut calls = 0;
            Box::new(move |data, _, _| {
                calls += 1;
                assert!(calls <= n, "a render that fails");
                data.fill(0);
            })
        };
        let (errs, on_error) = errors();
        let stream = dac.start(want(48_000, 24), panics_after(50), on_error).unwrap();
        wait_for("the stream to end", || !stream.is_running());
        // (`is_running` goes false a moment before on_error is called.)
        wait_for("on_error", || !errs.lock().unwrap().is_empty());
        assert_eq!(*errs.lock().unwrap(), [UsbAudioError::Io { op: "the streaming thread panicked", errno: 0 }]);
        assert_eq!(fake.events().last(), Some(&Ev::SetAlt(1, 0)));
        assert!(dac.is_connected());
        drop(stream);
        let stream = dac.start(want(48_000, 24), silence(), errors().1).unwrap();
        wait_for("audio", || stream.stats().frames > 10_000);
        drop(stream);

        // Panics while priming, before start heard back: start fails, on_error stays quiet.
        let (errs, on_error) = errors();
        let r = dac.start(want(48_000, 24), panics_after(2), on_error);
        assert_eq!(r.err(), Some(UsbAudioError::Io { op: "the streaming thread ended", errno: 0 }));
        assert!(errs.lock().unwrap().is_empty());
        assert_eq!(fake.events().last(), Some(&Ev::SetAlt(1, 0)));
        assert!(dac.start(want(48_000, 24), silence(), errors().1).is_ok());
    }

    /// A device that stops completing transfers: the stream reports it within about a
    /// second, and stopping one never hangs.
    #[test]
    fn stall_and_stop_never_hang() {
        let fake = q7_fake(6 << 16);
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        let (errs, on_error) = errors();
        let stream = dac.start(want(48_000, 24), silence(), on_error).unwrap();
        wait_for("audio", || fake.st().out_packets.len() > 100);
        fake.st().frozen = true;
        let t = Instant::now();
        wait_for("the stall", || !stream.is_running());
        // (`is_running` goes false a moment before on_error is called.)
        wait_for("on_error", || !errs.lock().unwrap().is_empty());
        assert!(t.elapsed() < Duration::from_secs(4));
        assert_eq!(*errs.lock().unwrap(), [UsbAudioError::Stalled]);
        drop(stream);
        assert_eq!(fake.events().last(), Some(&Ev::SetAlt(1, 0)));

        // Stopped while frozen: back within the drain time, URBs left to the "kernel".
        fake.st().frozen = false;
        fake.st().pending.clear();
        let (errs, on_error) = errors();
        let stream = dac.start(want(48_000, 24), silence(), on_error).unwrap();
        wait_for("audio", || fake.st().out_packets.len() > 300);
        fake.st().frozen = true;
        let t = Instant::now();
        drop(stream);
        assert!(t.elapsed() < Duration::from_secs(3), "{:?}", t.elapsed());
        assert!(errs.lock().unwrap().is_empty(), "stopped, not failed");
        assert_eq!(fake.events().last(), Some(&Ev::SetAlt(1, 0)));
    }

    // ---- Native DSD ------------------------------------------------------------------------

    mod native {
        use super::super::super::dsd::{self, DsdProfile, DsdRate, ModeSwitch, NativeSpec, SwitchIndex};
        use super::*;

        /// The Q7's profile, from its real descriptors.
        fn q7_profile(dac: &UsbDac<Fake>) -> DsdProfile {
            let d = dac.device();
            dsd::resolve(d.vendor_id, d.product_id, d.bcd_device, &dac.function().streams, None, None).profile.unwrap()
        }

        /// Writes music (`byte`, which the stream's silence must not be) on `Fill::Audio`,
        /// leaves the pre-filled silence on `Fill::Idle`, and counts the music transfers.
        fn music(byte: u8) -> (Render, Arc<AtomicU64>) {
            let n = Arc::new(AtomicU64::new(0));
            let count = n.clone();
            let render: Render = Box::new(move |data, _, fill| {
                if fill == Fill::Audio {
                    data.fill(byte);
                    count.fetch_add(1, Ordering::Relaxed);
                }
            });
            (render, n)
        }

        fn play(dac: &UsbDac<Fake>, spec: NativeSpec) -> StreamInfo {
            let (render, n) = music(0);
            let stream = dac.start_native(spec, render, errors().1).unwrap();
            wait_for("music", || n.load(Ordering::Relaxed) >= 20);
            let info = stream.info().clone();
            assert_eq!((stream.out_format(), stream.wire()), (None, Wire::Native(spec.profile.layout)));
            drop(stream);
            info
        }

        fn vendor(events: &[Ev]) -> Vec<(u16, u16)> {
            events
                .iter()
                .filter_map(|e| match e {
                    Ev::Control(0x40..=0x43, _, value, index, _) => Some((*value, *index)),
                    _ => None,
                })
                .collect()
        }

        /// The Q7's raw alt: its clock runs the DSD64-DSD512 frame rates of both families
        /// (88.2 to 768 kHz), the alt's 776-byte packets carry them; DSD1024 isn't on the
        /// clock. A stream sets the clock to DSD/32 and selects alt 3; it opens with 300 ms
        /// of DSD silence (0x69), and closes with 60 ms of it after the music.
        #[test]
        fn dsd64_on_the_q7() {
            let fake = q7_fake(0);
            let dac = open(&fake, &fixtures::q7_real(), UsbSpeed::High);
            let p = q7_profile(&dac);
            fake.clear();
            let caps = dac.raw_caps(&p).unwrap();
            use DsdRate as R;
            assert_eq!(caps.rates, [R::DSD64, R::DSD128, R::DSD256, R::DSD512, R::DSD64_48K, R::DSD128_48K, R::DSD256_48K, R::DSD512_48K]);
            assert!(caps.too_big.is_empty());
            assert!(caps.clock_ranges.contains(&"705600".to_string()));
            assert!(fake.events().iter().all(|e| !matches!(e, Ev::Control(0x21, ..) | Ev::SetAlt(..))), "nothing is set to ask");
            fake.clear();
            assert_eq!(dac.raw_caps(&p).unwrap(), caps);
            assert!(fake.events().is_empty(), "asked once");

            let info = play(&dac, NativeSpec { dsd: R::DSD64, profile: p });
            assert_eq!((info.rate, info.interface, info.alt_setting, info.native), (88_200, 1, 3, Some(dsd::DsdLayout::U32_BE)));
            assert_eq!(info.lead_in_frames, 26_460);
            let st = fake.st();
            let alts: Vec<&Ev> = st.events.iter().filter(|e| matches!(e, Ev::SetAlt(..))).collect();
            assert_eq!(alts, [&Ev::SetAlt(1, 0), &Ev::SetAlt(1, 3), &Ev::SetAlt(1, 0)]);
            assert!(st.events.iter().any(|e| matches!(e, Ev::Control(0x21, 0x01, 0x0100, _, b) if b[..] == 88_200u32.to_le_bytes())));
            assert!(vendor(&st.events).is_empty(), "no vendor request without a switch");
            assert!(st.out_data[..26_460 * 8].iter().all(|&b| b == 0x69), "the lead-in is DSD silence");
            let data: Vec<u8> = st.out_tail.iter().copied().collect();
            let last_music = data.iter().rposition(|&b| b == 0).unwrap();
            let tail = data.len() - last_music - 1;
            assert!(tail >= 5_292 * 8, "60 ms of silence after the music: {tail} bytes");
            assert!(data[last_music + 1..].iter().all(|&b| b == 0x69));
            assert!(st.out_packets.iter().all(|&p| p % 8 == 0 && p <= 776), "whole frames, within the packets");
        }

        /// The same rate again: the DAC is still locked, no lead-in. PCM or another rate in
        /// between: a lead-in again.
        #[test]
        fn lead_in_only_when_the_dac_locks_anew() {
            let fake = q7_fake(0);
            let dac = open(&fake, &fixtures::q7_real(), UsbSpeed::High);
            let p = q7_profile(&dac);
            let dsd64 = NativeSpec { dsd: DsdRate::DSD64, profile: p };
            assert_eq!(play(&dac, dsd64).lead_in_frames, 26_460);
            assert_eq!(play(&dac, dsd64).lead_in_frames, 0);
            // PCM at the same frame rate is another lock (another alt, another format).
            let stream = dac.start(want(88_200, 24), silence(), errors().1).unwrap();
            assert_eq!((stream.info().native, stream.info().lead_in_frames), (None, 26_460));
            drop(stream);
            assert_eq!(play(&dac, dsd64).lead_in_frames, 26_460);
            assert_eq!(play(&dac, NativeSpec { dsd: DsdRate::DSD128, ..dsd64 }).lead_in_frames, 52_920);
        }

        /// A native stream starts with 32 ms queued and, when the reaping thread stalls longer,
        /// grows to 64; PCM keeps its 12 and 24 (see `the_queue_grows_after_underruns`).
        #[test]
        fn a_native_queue_starts_deeper_and_grows_further() {
            let fake = q7_fake(0);
            let dac = open(&fake, &fixtures::q7_real(), UsbSpeed::High);
            let spec = NativeSpec { dsd: DsdRate::DSD64, profile: q7_profile(&dac) };
            let info = play(&dac, spec);
            assert_eq!((info.urbs, info.queued_us), (16, 32_000));
            fake.st().stall_every = 50;
            fake.st().stall_us = 80_000;
            let (render, _) = music(0);
            let stream = dac.start_native(spec, render, errors().1).unwrap();
            wait_for("the queue at its largest", || stream.stats().queued_us == 64_000);
        }

        /// A profile's vendor switch: sent with alt 0 before the clock, once while the DAC
        /// stays in DSD; switched back before the next PCM stream and when the DAC is given
        /// back. A switch that fails is no start, and nothing to switch back.
        #[test]
        fn a_vendor_switch_goes_and_comes_back() {
            let m = ModeSwitch { request_type: 0x41, request: 0x7A, index: SwitchIndex::StreamingInterface, value_dsd: 1, value_pcm: 0, settle_ms: 20 };
            let fake = q7_fake(0);
            let dac = open(&fake, &fixtures::q7_real(), UsbSpeed::High);
            let spec = NativeSpec { dsd: DsdRate::DSD64, profile: DsdProfile { mode_switch: Some(m), ..q7_profile(&dac) } };
            fake.clear();
            play(&dac, spec);
            let ev = fake.events();
            assert_eq!(vendor(&ev), [(1, 1)]);
            let switch = ev.iter().position(|e| matches!(e, Ev::Control(0x41, ..))).unwrap();
            assert_eq!(ev[switch - 1], Ev::SetAlt(1, 0), "at alt 0");
            assert!(ev[switch + 1..].iter().any(|e| matches!(e, Ev::Control(0x21, 0x01, 0x0100, ..))), "before the clock");
            fake.clear();
            play(&dac, spec);
            assert!(vendor(&fake.events()).is_empty(), "still in DSD");
            drop(dac.start(want(96_000, 24), silence(), errors().1).unwrap());
            assert_eq!(vendor(&fake.events()), [(0, 1)], "back to PCM");
            fake.clear();
            drop(dac.start(want(44_100, 24), silence(), errors().1).unwrap());
            assert!(vendor(&fake.events()).is_empty());
            play(&dac, spec);
            fake.clear();
            drop(dac);
            let ev = fake.events();
            assert_eq!(vendor(&ev), [(0, 1)], "given back in PCM");
            let back = ev.iter().position(|e| matches!(e, Ev::Control(0x41, ..))).unwrap();
            assert!(ev[back..].iter().any(|e| matches!(e, Ev::Release(_))) && !ev[..back].iter().any(|e| matches!(e, Ev::Release(_))));
            assert!(!ev.contains(&Ev::Reset));

            // A switch back that fails twice: a bus reset, after the releases and before the
            // kernel's drivers bind again.
            let fake = q7_fake(0);
            let dac = open(&fake, &fixtures::q7_real(), UsbSpeed::High);
            play(&dac, spec);
            fake.st().vendor_error = Some(STALL_ERR);
            fake.clear();
            drop(dac);
            let ev = fake.events();
            assert_eq!(vendor(&ev), [(0, 1), (0, 1)]);
            let reset = ev.iter().position(|e| *e == Ev::Reset).expect("a reset");
            assert!(ev[..reset].iter().any(|e| matches!(e, Ev::Release(_))) && !ev[..reset].iter().any(|e| matches!(e, Ev::Attach(_))));
            assert!(ev[reset..].iter().any(|e| matches!(e, Ev::Attach(_))));

            // A DAC that refuses the switch: no stream, and PCM after it gets no PCM switch.
            let fake = q7_fake(0);
            fake.st().vendor_error = Some(STALL_ERR);
            let dac = open(&fake, &fixtures::q7_real(), UsbSpeed::High);
            assert!(dac.start_native(spec, silence(), errors().1).is_err());
            fake.clear();
            drop(dac.start(want(96_000, 24), silence(), errors().1).unwrap());
            assert!(vendor(&fake.events()).is_empty());
        }

        /// A switch that fails some other way may have gone through: no PCM stream starts until
        /// a switch back to PCM went through. A switch back that times out is tried again by
        /// the next PCM stream.
        #[test]
        fn an_unknown_vendor_mode_is_made_pcm() {
            let m = ModeSwitch { request_type: 0x41, request: 0x7A, index: SwitchIndex::StreamingInterface, value_dsd: 1, value_pcm: 0, settle_ms: 20 };
            let timeout = UsbAudioError::Io { op: "control transfer", errno: 110 };
            let fake = q7_fake(0);
            let dac = open(&fake, &fixtures::q7_real(), UsbSpeed::High);
            let spec = NativeSpec { dsd: DsdRate::DSD64, profile: DsdProfile { mode_switch: Some(m), ..q7_profile(&dac) } };
            fake.st().vendor_error = Some(timeout.clone());
            assert!(dac.start_native(spec, silence(), errors().1).is_err());
            // A refusal of the switch back says nothing of the mode: no PCM yet.
            fake.st().vendor_error = Some(STALL_ERR);
            fake.clear();
            assert!(dac.start(want(96_000, 24), silence(), errors().1).is_err());
            assert_eq!(vendor(&fake.events()), [(0, 1)]);
            fake.st().vendor_error = None;
            fake.clear();
            drop(dac.start(want(96_000, 24), silence(), errors().1).unwrap());
            assert_eq!(vendor(&fake.events()), [(0, 1)], "switched back: PCM");
            fake.clear();
            drop(dac.start(want(96_000, 24), silence(), errors().1).unwrap());
            assert!(vendor(&fake.events()).is_empty());

            // In DSD for sure, then the switch back times out: no PCM stream on a DAC that may
            // still be in DSD, and the next one tries again.
            fake.st().vendor_error = None;
            play(&dac, spec);
            fake.st().vendor_error = Some(timeout);
            assert!(dac.start(want(96_000, 24), silence(), errors().1).is_err());
            fake.st().vendor_error = None;
            fake.clear();
            drop(dac.start(want(96_000, 24), silence(), errors().1).unwrap());
            assert_eq!(vendor(&fake.events()), [(0, 1)]);
        }

        /// What the report says of the clock is what it answered. A UAC 2.0 raw alt without a
        /// clock to set has no rates.
        #[test]
        fn raw_caps_say_what_the_clock_said() {
            // A clock that gives no range: every rate the packets carry, to be checked when set.
            let fake = q7_fake(0);
            fake.st().clocks[0].ranges.clear();
            let dac = open(&fake, &fixtures::q7_real(), UsbSpeed::High);
            let caps = dac.raw_caps(&q7_profile(&dac)).unwrap();
            assert_eq!(caps.rates.len(), 8);
            assert_eq!(caps.clock_ranges, [format!("clock {} gives no range", fake.st().clocks[0].id)]);

            let fake = q7_fake(0);
            let mut dac = open(&fake, &fixtures::q7_real(), UsbSpeed::High);
            let p = q7_profile(&dac);
            for a in dac.function.streams.iter_mut().filter(|a| a.format == FormatKind::RawData) {
                a.clock = None;
            }
            assert_eq!(dac.raw_caps(&p).unwrap().rates, []);
        }

        /// Native DSD starts only at a rate the raw alt's clock was shown to run: not on a
        /// fixed clock that says nothing, nor through a fixed selector that doesn't say which
        /// input it has (no stream could start through it).
        #[test]
        fn native_rates_need_evidence() {
            let raw_clock = |dac: &mut UsbDac<Fake>, f: &dyn Fn(ClockSource) -> ClockNode| {
                for a in dac.function.streams.iter_mut().filter(|a| a.format == FormatKind::RawData) {
                    let src = *a.clock.as_ref().and_then(|c| c.sources().first().copied()).expect("the Q7's raw alt has a clock");
                    a.clock = Some(f(src));
                }
            };
            let dsd64 = |p| NativeSpec { dsd: DsdRate::DSD64, profile: p };
            let no = Some(UsbAudioError::NoNativeAlt { dsd: DsdRate::DSD64.hz() });

            // A fixed clock that answers neither RANGE nor CUR.
            let fake = q7_fake(0);
            let mut dac = open(&fake, &fixtures::q7_real(), UsbSpeed::High);
            let id = fake.st().clocks[0].id;
            fake.st().clocks.clear();
            raw_clock(&mut dac, &|src| ClockNode::Source(ClockSource { frequency: Access::ReadOnly, ..src }));
            let p = q7_profile(&dac);
            let caps = dac.raw_caps(&p).unwrap();
            assert_eq!((caps.rates, caps.clock_ranges), (vec![], vec![format!("fixed clock {id} says nothing")]));
            assert_eq!(dac.start_native(dsd64(p), silence(), errors().1).err(), no);

            // A fixed selector in front of it: unknown input, nothing; a known one, its rates.
            for (pin, rates) in [(None, 0), (Some(1), 8)] {
                let fake = q7_fake(0);
                if let Some(pin) = pin {
                    fake.st().selectors = vec![(0x77, pin)];
                }
                let mut dac = open(&fake, &fixtures::q7_real(), UsbSpeed::High);
                raw_clock(&mut dac, &|src| ClockNode::Selector { id: 0x77, control: Access::ReadOnly, inputs: vec![ClockNode::Source(src), ClockNode::Missing(0x78)] });
                let p = q7_profile(&dac);
                assert_eq!(dac.raw_caps(&p).unwrap().rates.len(), rates, "pin {pin:?}");
                if pin.is_none() {
                    assert_eq!(dac.start_native(dsd64(p), silence(), errors().1).err(), no);
                } else {
                    play(&dac, dsd64(p));
                }
            }
        }

        /// A native stream starts on the clock that showed it runs the rate: a programmable
        /// selector leaves a current input whose fixed clock doesn't say for one that does. A
        /// fixed clock that lists the rate but runs another now is no source, and no refusal
        /// to remember either (PCM keeps taking a clock at its word, as before).
        #[test]
        fn native_starts_on_the_clock_that_showed_the_rate() {
            let raw_clock = |dac: &mut UsbDac<Fake>, f: &dyn Fn(ClockSource) -> ClockNode| {
                for a in dac.function.streams.iter_mut().filter(|a| a.format == FormatKind::RawData) {
                    let src = *a.clock.as_ref().and_then(|c| c.sources().first().copied()).expect("the Q7's raw alt has a clock");
                    a.clock = Some(f(src));
                }
            };
            let dsd64 = |p| NativeSpec { dsd: DsdRate::DSD64, profile: p };
            let fake = q7_fake(0);
            fake.st().selectors = vec![(0x77, 1)];
            let mut dac = open(&fake, &fixtures::q7_real(), UsbSpeed::High);
            raw_clock(&mut dac, &|src| ClockNode::Selector {
                id: 0x77,
                control: Access::Programmable,
                inputs: vec![
                    ClockNode::Source(ClockSource { id: 0x78, frequency: Access::ReadOnly, ..src }),
                    ClockNode::Source(src),
                ],
            });
            let p = q7_profile(&dac);
            assert!(dac.raw_caps(&p).unwrap().rates.contains(&DsdRate::DSD64));
            play(&dac, dsd64(p));
            assert_eq!(fake.st().selectors[0].1, 2);

            // A fixed clock that lists DSD64's rate and runs another now.
            let fake = q7_fake(0);
            let mut dac = open(&fake, &fixtures::q7_real(), UsbSpeed::High);
            raw_clock(&mut dac, &|src| ClockNode::Source(ClockSource { frequency: Access::ReadOnly, ..src }));
            let p = q7_profile(&dac);
            let frame = p.layout.frame_rate(DsdRate::DSD64);
            assert_ne!(fake.st().clocks[0].rate, frame);
            assert!(dac.raw_caps(&p).unwrap().rates.contains(&DsdRate::DSD64));
            assert_eq!(dac.start_native(dsd64(p), silence(), errors().1).err(), Some(UsbAudioError::RateUnsupported { rate: frame }));
        }

        /// Late packets don't count as lead-out: it still runs to its end (or its deadline).
        #[test]
        fn the_lead_out_counts_what_went_out() {
            let fake = q7_fake(0);
            fake.st().exdev_every = 1;
            let dac = open(&fake, &fixtures::q7_real(), UsbSpeed::High);
            play(&dac, NativeSpec { dsd: DsdRate::DSD64, profile: q7_profile(&dac) });
            let st = fake.st();
            let tail = st.out_tail.len() - st.out_tail.iter().rposition(|&b| b == 0).unwrap() - 1;
            assert!(tail >= 5_292 * 8, "{tail}");
        }

        /// DSD1024 is 1411.2 bytes a microframe as U32 stereo: more than one 1024-byte
        /// transaction. A raw alt without extra transactions lists it as too big; one with
        /// three a microframe plays it, in whole frames of 176 or 177.
        #[test]
        fn dsd1024_needs_a_high_bandwidth_alt() {
            let mut rates = Q7_RATES.to_vec();
            rates.extend([1_411_200, 1_536_000]);
            let fast_clock = || {
                let fake = q7_fake(0);
                fake.st().clocks[0].ranges = exact(&rates);
                fake
            };
            let fake = fast_clock();
            let dac = open(&fake, &fixtures::q7_real(), UsbSpeed::High);
            let p = q7_profile(&dac);
            assert_eq!(dac.raw_caps(&p).unwrap().too_big, [DsdRate::DSD1024, DsdRate::DSD1024_48K]);
            let spec = NativeSpec { dsd: DsdRate::DSD1024, profile: p };
            assert_eq!(dac.start_native(spec, silence(), errors().1).err(), Some(UsbAudioError::NoNativeAlt { dsd: 45_158_400 }));

            let fake = fast_clock();
            let mut dac = open(&fake, &fixtures::q7_real(), UsbSpeed::High);
            for a in dac.function.streams.iter_mut().filter(|a| a.format == FormatKind::RawData) {
                a.endpoint.max_packet_bytes = 3 * 1024;
            }
            let caps = dac.raw_caps(&p).unwrap();
            assert!(caps.rates.contains(&DsdRate::DSD1024) && caps.rates.contains(&DsdRate::DSD1024_48K) && caps.too_big.is_empty());
            let info = play(&dac, spec);
            assert_eq!(info.rate, 1_411_200);
            let st = fake.st();
            assert!(st.out_packets.iter().all(|&b| b == 176 * 8 || b == 177 * 8), "176.4 frames a microframe");
        }

        /// PCM and DoP stop at once, as they always did: no lead-out, the last thing played is
        /// music rendered before the stop.
        #[test]
        fn pcm_has_no_lead_out() {
            let fake = q7_fake(0);
            let dac = open(&fake, &fixtures::q7_real(), UsbSpeed::High);
            for w in [want(96_000, 24), Want { rate: 176_400, source_bits: 24, dop: true }] {
                let (render, n) = music(0xAB);
                let stream = dac.start(w, render, errors().1).unwrap();
                wait_for("music", || n.load(Ordering::Relaxed) >= 20);
                drop(stream);
                assert_eq!(fake.st().out_tail.back(), Some(&0xAB), "{w:?}");
            }
        }
    }

    #[test]
    fn errors_read_well() {
        assert_eq!(UsbAudioError::Busy { interface: 1 }.to_string(), "another app is using the USB device (interface 1)");
        assert_eq!(
            UsbAudioError::RateNotAccepted { rate: 96_000, got: Some(44_100) }.to_string(),
            "the DAC was set to 96000 Hz but runs at 44100 Hz"
        );
        assert_eq!(UsbAudioError::Io { op: "control transfer", errno: 32 }.to_string(), "control transfer: stalled (errno 32)");
        assert_eq!(UsbAudioError::Io { op: "x", errno: 999 }.to_string(), "x: errno 999");
    }

    /// FNV-1a, 64-bit: a fixed, host-independent digest for the pins below.
    pub(in crate::usb_audio) fn fnv(h: &mut u64, bytes: &[u8]) {
        for &b in bytes {
            *h ^= u64::from(b);
            *h = h.wrapping_mul(0x0100_0000_01b3);
        }
    }

    /// Pins today's PCM and DoP streams, before native DSD is added beside them. Each case
    /// plays twice on one DAC: the first stream from its start into the music (the lead-in,
    /// the control requests and alt settings of the start and the stop, which fill each
    /// transfer got), the second with the DAC still locked, so it has no lead-in and its
    /// first 600 packets are all music. The render writes a running counter for music and
    /// nothing for idle, so the bytes also pin what the stream puts under a render that leaves
    /// some unwritten. A change here means the wire changed for listeners who never chose
    /// native DSD.
    #[test]
    fn pcm_and_dop_streams_are_pinned() {
        struct Case {
            raw: fn() -> Vec<u8>,
            speed: UsbSpeed,
            fake: fn() -> Fake,
            want: Want,
        }
        let q7 = || q7_fake(0);
        let q7_fb = || q7_fake(0x5_8333);
        let uac1 = || Fake::with(|s| s.uac1_get_stalls = true);
        let uac1_fb = || Fake::with(|s| s.feedback = ((44.1 * 16_384.0f64).round() as u32).to_le_bytes()[..3].to_vec());
        let dop = |rate| Want { rate, source_bits: 24, dop: true };
        let cases = [
            Case { raw: fixtures::q7_like, speed: UsbSpeed::High, fake: q7, want: want(44_100, 16) },
            Case { raw: fixtures::q7_like, speed: UsbSpeed::High, fake: q7_fb, want: want(44_100, 24) },
            Case { raw: fixtures::q7_like, speed: UsbSpeed::High, fake: q7, want: want(96_000, 24) },
            Case { raw: fixtures::q7_like, speed: UsbSpeed::High, fake: q7, want: want(768_000, 32) },
            Case { raw: fixtures::q7_like, speed: UsbSpeed::High, fake: q7, want: dop(176_400) },
            Case { raw: fixtures::q7_like, speed: UsbSpeed::High, fake: q7_fb, want: dop(352_800) },
            Case { raw: fixtures::q7_like, speed: UsbSpeed::High, fake: q7, want: dop(705_600) },
            Case { raw: fixtures::uac1_adaptive_dongle, speed: UsbSpeed::Full, fake: uac1, want: want(44_100, 16) },
            Case { raw: fixtures::uac1_async_24bit, speed: UsbSpeed::Full, fake: uac1_fb, want: dop(88_200) },
        ];
        let mut got = Vec::new();
        for (i, c) in cases.iter().enumerate() {
            let fake = (c.fake)();
            let dac = open(&fake, &(c.raw)(), c.speed);
            fake.clear();
            let mut h = 0xcbf2_9ce4_8422_2325u64;
            for run in 0..2 {
                let calls: Arc<Mutex<Vec<(Fill, usize)>>> = Arc::default();
                let log = calls.clone();
                let mut counter = 0u8;
                let render: Render = Box::new(move |data, frames, fill| {
                    log.lock().unwrap().push((fill, frames));
                    if fill == Fill::Audio {
                        for b in data.iter_mut() {
                            *b = counter;
                            counter = counter.wrapping_add(1);
                        }
                    }
                });
                let stream = dac.start(c.want, render, errors().1).unwrap();
                let info = stream.info().clone();
                let audio = || calls.lock().unwrap().iter().filter(|c| c.0 == Fill::Audio).count();
                wait_for("music", || audio() >= 20 && fake.st().out_packets.len() >= 600);
                drop(stream);
                let mut s = fake.st();
                // The fields one by one, so a field added for native DSD doesn't move the pin.
                let f = &info;
                let fields = format!(
                    "{} {} {} {} {} {} {:?} {:?} {} {} {} {}",
                    f.rate, f.channels, f.bit_resolution, f.subslot_bytes, f.interface, f.alt_setting, f.speed, f.feedback,
                    f.urbs, f.packets_per_urb, f.queued_us, f.lead_in_frames
                );
                fnv(&mut h, fields.as_bytes());
                fnv(&mut h, format!("{:?}", s.events).as_bytes());
                let calls = calls.lock().unwrap();
                let first_audio = calls.iter().position(|c| c.0 == Fill::Audio).unwrap();
                assert_eq!(first_audio == 0, run == 1, "a lead-in on the first run only");
                fnv(&mut h, format!("{:?}", &calls[..first_audio + 20]).as_bytes());
                if run == 0 {
                    // The lead-in as the DAC gets it: what the stream sends where the render
                    // writes nothing.
                    let bytes: usize = s.out_packets[..600].iter().map(|&p| p as usize).sum();
                    fnv(&mut h, &s.out_data[..bytes]);
                }
                if run == 1 {
                    let packets = &s.out_packets[..600];
                    fnv(&mut h, format!("{packets:?}").as_bytes());
                    let bytes: usize = packets.iter().map(|&p| p as usize).sum();
                    assert!(s.out_data[..bytes].iter().any(|&b| b != 0), "music in the pinned bytes");
                    fnv(&mut h, &s.out_data[..bytes]);
                }
                println!("case {i} run {run}: {:?} on alt {}, {} idle transfers", c.want, info.alt_setting, first_audio);
                s.events.clear();
                s.out_packets.clear();
                s.out_data.clear();
            }
            got.push(h);
        }
        const PINNED: [u64; 9] = [
            0x38d4_c828_920e_7584,
            0x3146_bc9b_7335_4794,
            0x3c33_cc48_4a3b_7d2b,
            0x01c4_7eb0_b92d_8b33,
            0x1c43_ef5d_6050_7d8b,
            0x53da_9b72_9f18_c679,
            0x294e_b241_5d85_cb6e,
            0x7af8_3b02_39dc_4606,
            0xde96_1394_3a4d_2bb6,
        ];
        assert_eq!(got, PINNED, "today's PCM/DoP wire changed: {got:#018x?}");
    }
}
