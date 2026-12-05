//! Android output: AAudio for the samples, the Java AudioManager (over JNI) for devices, and
//! our own USB Audio driver for USB DACs.
//!
//! - **Our own driver** (USB DACs, "Bit-perfect for USB DACs" on): many phones have no
//!   bit-perfect USB mixer, so Android resamples everything to 48 kHz. There we take the DAC
//!   from Android (`UsbManager` hands us its file descriptor, through `UsbAudio.kt`) and stream
//!   to it ourselves over usbfs ([`crate::usb_audio`]), as USB Audio Player Pro does. Android
//!   loses the DAC as a sound device while we hold it; we give it back when playback moves to
//!   another output or through Android, when the switch goes off, a few seconds after
//!   playback stops (see [`IDLE_RELEASE`]), and during a long pause ([`Player::release_output`]).
//!   A DAC a crashed run of the app left without its kernel driver is given back at start-up
//!   ([`give_back_orphans`]). Whatever keeps our driver from opening the DAC
//!   falls back to the paths below, so no phone plays worse than before it. Android's volume
//!   keys don't reach a DAC we hold: a DAC with a volume of its own (a feature unit) gets them
//!   instead, through the media session; one without gets the player's software volume, which
//!   scales the samples below 100 % and leaves them alone at 100 % (see [`output_volume`]).
//! - **Bit-perfect mixer** (Android 14+, USB DACs): Android can hand a USB device to one app
//!   unmixed — `AudioManager.setPreferredMixerAttributes` with a *bit-perfect* mixer. We pick
//!   one at the track's rate in the DAC's own integer format, open an AAudio stream in exactly
//!   that format, and Android passes our samples through untouched (no volume, no resampling).
//!   This is also what carries DoP.
//! - **Everything else** (speaker, wired, Bluetooth, older Android): the Android mixer, at its
//!   own rate; we resample to it ourselves rather than leave it to Android.

use std::collections::{HashMap, HashSet};
use std::ops::Deref;
use std::os::fd::{FromRawFd, OwnedFd};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, Condvar, LazyLock, Mutex};
use std::time::{Duration, Instant};

use anyhow::{Context, Result, anyhow, bail};
use jni::objects::{JByteArray, JClass, JIntArray, JObject, JObjectArray, JString, JValue};
use jni::sys::{jboolean, jint};
use jni::{JNIEnv, JavaVM};
use ndk::audio::{
    AudioCallbackResult, AudioContentType, AudioDirection, AudioError, AudioFormat, AudioPerformanceMode,
    AudioSharingMode, AudioStream, AudioStreamBuilder, AudioUsage,
};

use crate::UserError;
use crate::decode::Track;
use crate::output::{self, OutBuf, OutFormat, PlayOptions, Playback, SignalPath, SoftVolume, StreamFormat, Transport};
use crate::player::{OutputVolume, VolumeKind};
use crate::rate::RateRange;
use crate::usb_audio::listing::{self, Caps, Known, Memory, UsbEntry, direct_id};
use crate::usb_audio::requests::{rate_ranges, volume_to_db};
use crate::usb_audio::volume::software_gain;
use crate::usb_audio::{Fill, OnError, Render, StreamInfo, UsbAudioError, UsbDac, UsbStream, Usbfs, Volume, Want};

// android.media constants (AudioDeviceInfo.TYPE_*, AudioFormat.ENCODING_*, …).
const GET_DEVICES_OUTPUTS: i32 = 2;
const MIXER_BEHAVIOR_BIT_PERFECT: i32 = 1;
const ENCODING_PCM_16BIT: i32 = 2;
const ENCODING_PCM_FLOAT: i32 = 4;
const ENCODING_PCM_24BIT_PACKED: i32 = 21;
const ENCODING_PCM_32BIT: i32 = 22;
const CHANNEL_OUT_STEREO: i32 = 12;
const USAGE_MEDIA: i32 = 1;
const CONTENT_TYPE_MUSIC: i32 = 2;
// AAudio formats the ndk crate has no names for.
const AAUDIO_FORMAT_PCM_I24_PACKED: i32 = 3;
const AAUDIO_FORMAT_PCM_I32: i32 = 4;

// ---------------------------------------------------------------------------------------------
// JNI plumbing
// ---------------------------------------------------------------------------------------------

/// Run `f` with a JNI env attached to this thread and the app's Context.
fn with_env<R>(f: impl FnOnce(&mut JNIEnv, &JObject) -> jni::errors::Result<R>) -> Result<R> {
    let ctx = ndk_context::android_context();
    // SAFETY: ndk-context holds the process's JavaVM and a global ref to the app Context,
    // valid for the life of the process.
    let vm = unsafe { JavaVM::from_raw(ctx.vm().cast()) }?;
    let mut env = vm.attach_current_thread_permanently()?;
    let context = unsafe { JObject::from_raw(ctx.context().cast()) };
    let r = env.with_local_frame(64, |env| f(env, &context));
    if env.exception_check().unwrap_or(false) {
        let _ = env.exception_describe();
        let _ = env.exception_clear();
    }
    r.map_err(|e| anyhow!("JNI: {e}"))
}

fn sdk_int(env: &mut JNIEnv) -> jni::errors::Result<i32> {
    env.get_static_field("android/os/Build$VERSION", "SDK_INT", "I")?.i()
}

fn audio_manager<'a>(env: &mut JNIEnv<'a>, context: &JObject) -> jni::errors::Result<JObject<'a>> {
    let name = env.new_string("audio")?;
    env.call_method(context, "getSystemService", "(Ljava/lang/String;)Ljava/lang/Object;", &[JValue::Object(&name)])?
        .l()
}

fn int_array(env: &mut JNIEnv, obj: JObject) -> jni::errors::Result<Vec<i32>> {
    let arr = JIntArray::from(obj);
    let len = env.get_array_length(&arr)? as usize;
    let mut v = vec![0; len];
    env.get_int_array_region(&arr, 0, &mut v)?;
    Ok(v)
}

fn java_string(env: &mut JNIEnv, obj: JObject) -> jni::errors::Result<String> {
    if obj.is_null() {
        return Ok(String::new());
    }
    let s = env.call_method(&obj, "toString", "()Ljava/lang/String;", &[])?.l()?;
    Ok(env.get_string(&JString::from(s))?.into())
}

/// The output AudioDeviceInfo objects, as local refs.
fn device_objects<'a>(env: &mut JNIEnv<'a>, am: &JObject) -> jni::errors::Result<Vec<JObject<'a>>> {
    let arr = JObjectArray::from(
        env.call_method(am, "getDevices", "(I)[Landroid/media/AudioDeviceInfo;", &[GET_DEVICES_OUTPUTS.into()])?.l()?,
    );
    let len = env.get_array_length(&arr)?;
    (0..len).map(|i| env.get_object_array_element(&arr, i)).collect()
}

/// One bit-perfect format a USB device offers.
#[derive(Debug, Clone, Copy, PartialEq)]
struct BitPerfect {
    rate: u32,
    encoding: i32,
}

impl BitPerfect {
    fn out_format(self) -> Option<(OutFormat, i32, u32)> {
        // (our writer, AAudio format, bits)
        match self.encoding {
            ENCODING_PCM_32BIT => Some((OutFormat::I32 { bits: 32 }, AAUDIO_FORMAT_PCM_I32, 32)),
            ENCODING_PCM_24BIT_PACKED => Some((OutFormat::I24Packed, AAUDIO_FORMAT_PCM_I24_PACKED, 24)),
            ENCODING_PCM_16BIT => Some((OutFormat::I16, i32::from(AudioFormat::PCM_I16), 16)),
            ENCODING_PCM_FLOAT => Some((OutFormat::F32, i32::from(AudioFormat::PCM_Float), 32)),
            _ => None,
        }
    }
    /// Integer formats first (what the DAC chip takes), widest first.
    fn rank(self) -> u32 {
        match self.encoding {
            ENCODING_PCM_32BIT => 0,
            ENCODING_PCM_24BIT_PACKED => 1,
            ENCODING_PCM_16BIT => 2,
            _ => 3,
        }
    }
}

/// Stereo bit-perfect mixer formats for a device (Android 14+, USB only), each with the Java
/// AudioMixerAttributes object to apply it.
fn bit_perfect_attrs<'a>(env: &mut JNIEnv<'a>, am: &JObject, dev: &JObject) -> jni::errors::Result<Vec<(BitPerfect, JObject<'a>)>> {
    if sdk_int(env)? < 34 {
        return Ok(Vec::new());
    }
    let list = env
        .call_method(am, "getSupportedMixerAttributes", "(Landroid/media/AudioDeviceInfo;)Ljava/util/List;", &[JValue::Object(dev)])?
        .l()?;
    let n = env.call_method(&list, "size", "()I", &[])?.i()?;
    let mut out = Vec::new();
    for i in 0..n {
        let attr = env.call_method(&list, "get", "(I)Ljava/lang/Object;", &[i.into()])?.l()?;
        if env.call_method(&attr, "getMixerBehavior", "()I", &[])?.i()? != MIXER_BEHAVIOR_BIT_PERFECT {
            continue;
        }
        let fmt = env.call_method(&attr, "getFormat", "()Landroid/media/AudioFormat;", &[])?.l()?;
        let rate = env.call_method(&fmt, "getSampleRate", "()I", &[])?.i()?;
        let encoding = env.call_method(&fmt, "getEncoding", "()I", &[])?.i()?;
        let mask = env.call_method(&fmt, "getChannelMask", "()I", &[])?.i()?;
        let bp = BitPerfect { rate: rate.max(0) as u32, encoding };
        if mask == CHANNEL_OUT_STEREO && rate > 0 && bp.out_format().is_some() {
            out.push((bp, attr));
        }
    }
    Ok(out)
}

fn media_attributes<'a>(env: &mut JNIEnv<'a>) -> jni::errors::Result<JObject<'a>> {
    let b = env.new_object("android/media/AudioAttributes$Builder", "()V", &[])?;
    let b = env.call_method(&b, "setUsage", "(I)Landroid/media/AudioAttributes$Builder;", &[USAGE_MEDIA.into()])?.l()?;
    let b = env
        .call_method(&b, "setContentType", "(I)Landroid/media/AudioAttributes$Builder;", &[CONTENT_TYPE_MUSIC.into()])?
        .l()?;
    env.call_method(&b, "build", "()Landroid/media/AudioAttributes;", &[])?.l()
}

fn find_device<'a>(env: &mut JNIEnv<'a>, am: &JObject, id: i32) -> jni::errors::Result<Option<JObject<'a>>> {
    for d in device_objects(env, am)? {
        if env.call_method(&d, "getId", "()I", &[])?.i()? == id {
            return Ok(Some(d));
        }
    }
    Ok(None)
}

/// Ask Android for the bit-perfect mixer at `want` on device `id`. True if it agreed.
fn prefer_bit_perfect(id: i32, want: BitPerfect) -> Result<bool> {
    with_env(|env, ctx| {
        let am = audio_manager(env, ctx)?;
        let Some(dev) = find_device(env, &am, id)? else { return Ok(false) };
        let Some((_, attr)) = bit_perfect_attrs(env, &am, &dev)?.into_iter().find(|(bp, _)| *bp == want) else {
            return Ok(false);
        };
        let aa = media_attributes(env)?;
        env.call_method(
            &am,
            "setPreferredMixerAttributes",
            "(Landroid/media/AudioAttributes;Landroid/media/AudioDeviceInfo;Landroid/media/AudioMixerAttributes;)Z",
            &[JValue::Object(&aa), JValue::Object(&dev), JValue::Object(&attr)],
        )?
        .z()
    })
}

/// Give the device back to the normal mixer (other apps' sound, system volume).
fn clear_bit_perfect(id: i32) {
    let _ = with_env(|env, ctx| {
        let am = audio_manager(env, ctx)?;
        let Some(dev) = find_device(env, &am, id)? else { return Ok(()) };
        let aa = media_attributes(env)?;
        env.call_method(
            &am,
            "clearPreferredMixerAttributes",
            "(Landroid/media/AudioAttributes;Landroid/media/AudioDeviceInfo;)Z",
            &[JValue::Object(&aa), JValue::Object(&dev)],
        )?;
        Ok(())
    });
}

/// The Android mixer's own rate.
fn mixer_rate(env: &mut JNIEnv, am: &JObject) -> jni::errors::Result<u32> {
    let key = env.new_string("android.media.property.OUTPUT_SAMPLE_RATE")?;
    let v = env.call_method(am, "getProperty", "(Ljava/lang/String;)Ljava/lang/String;", &[JValue::Object(&key)])?.l()?;
    Ok(java_string(env, v)?.parse().unwrap_or(48_000))
}

// ---------------------------------------------------------------------------------------------
// UsbManager (over JNI to UsbAudio.kt)
// ---------------------------------------------------------------------------------------------

/// Longest wait for the user to answer "Allow BitSpring to access …?".
const PERMISSION_WAIT: Duration = Duration::from_secs(60);
/// A DAC we hold with nothing playing on it goes back to Android after this. Within one
/// playlist the next track starts straight after the last one is dropped (rate changes too),
/// so this only runs out once the listener has stopped (or the queue ended: the app drops its
/// player 5 s after that), and other apps get the DAC back then.
pub const IDLE_RELEASE: Duration = Duration::from_secs(5);
/// After giving a DAC back, how long Android may take to list it again before we play through it.
const ANDROID_BACK: Duration = Duration::from_secs(2);
/// How often a stream on our driver logs its counters.
const STATS_EVERY: Duration = Duration::from_secs(10);
/// A volume level set is written out this long after the first change (see [`save_volume_soon`]).
const VOLUME_SAVE_AFTER: Duration = Duration::from_secs(2);

/// Our Kotlin `UsbAudio`, through the app's class loader (a native thread's default one can't
/// see app classes).
fn usb_class<'a>(env: &mut JNIEnv<'a>, context: &JObject) -> jni::errors::Result<JClass<'a>> {
    let loader = env.call_method(context, "getClassLoader", "()Ljava/lang/ClassLoader;", &[])?.l()?;
    let name = env.new_string("dev.local.hifi.UsbAudio")?;
    let class = env.call_method(&loader, "loadClass", "(Ljava/lang/String;)Ljava/lang/Class;", &[JValue::Object(&name)])?.l()?;
    Ok(JClass::from(class))
}

static LIST_FAILED: AtomicBool = AtomicBool::new(false);

/// The USB audio devices attached now. Cheap, opens nothing, never asks the user.
fn usb_devices() -> Vec<UsbEntry> {
    let lines = with_env(|env, ctx| {
        let class = usb_class(env, ctx)?;
        let arr = JObjectArray::from(
            env.call_static_method(&class, "list", "(Landroid/content/Context;)[Ljava/lang/String;", &[JValue::Object(ctx)])?.l()?,
        );
        let n = env.get_array_length(&arr)?;
        let mut out = Vec::new();
        for i in 0..n {
            let s = env.get_object_array_element(&arr, i)?;
            out.push(java_string(env, s)?);
        }
        Ok(out)
    });
    match lines {
        Ok(lines) => lines.iter().filter_map(|l| UsbEntry::parse(l)).collect(),
        Err(e) => {
            if !LIST_FAILED.swap(true, Ordering::Relaxed) {
                log::warn!("USB direct: listing USB devices: {e:#}");
            }
            Vec::new()
        }
    }
}

/// Ask the user for access to `usb_id` and wait for the answer. None: no answer in time, or
/// the device is gone.
fn usb_request_permission(usb_id: i32, wait: Duration) -> Option<bool> {
    let r = with_env(|env, ctx| {
        let class = usb_class(env, ctx)?;
        env.call_static_method(
            &class,
            "requestPermission",
            "(Landroid/content/Context;IJ)I",
            &[JValue::Object(ctx), JValue::Int(usb_id), JValue::Long(wait.as_millis() as i64)],
        )?
        .i()
    });
    match r {
        Ok(1) => Some(true),
        Ok(0) => Some(false),
        Ok(_) => None,
        Err(e) => {
            log::warn!("USB direct: asking for access: {e:#}");
            None
        }
    }
}

/// Open `usb_id` (Kotlin keeps the connection until [`usb_close`]): our own file descriptor
/// for it, and its raw descriptors.
///
/// Kotlin duplicates the connection's descriptor itself, under the lock its detach handling
/// closes connections with, and hands over the duplicate: duplicating it here, after the call,
/// could pick up a number the detach had closed meanwhile and reused for another file.
fn usb_open(usb_id: i32) -> Result<(OwnedFd, Vec<u8>)> {
    let r = with_env(|env, ctx| {
        let class = usb_class(env, ctx)?;
        let fd = env.call_static_method(&class, "open", "(Landroid/content/Context;I)I", &[JValue::Object(ctx), JValue::Int(usb_id)])?.i()?;
        if fd < 0 {
            return Ok(None);
        }
        // SAFETY: Kotlin detached this duplicate from its ParcelFileDescriptor: it is open and
        // nobody else's. Owned from here, so an error below closes it.
        let owned = unsafe { OwnedFd::from_raw_fd(fd) };
        let o = env.call_static_method(&class, "descriptors", "(I)[B", &[JValue::Int(usb_id)])?.l()?;
        let raw = if o.is_null() { Vec::new() } else { env.convert_byte_array(JByteArray::from(o))? };
        Ok(Some((owned, raw)))
    });
    match r {
        Ok(Some(opened)) => Ok(opened),
        Ok(None) => bail!("Android didn't open the device"),
        Err(e) => {
            usb_close(usb_id);
            Err(e)
        }
    }
}

/// Tell Kotlin a stream on our own driver started (`on`) or stopped. Unlike AAudio, whose
/// audio server keeps the CPU awake for us, nothing else does while our driver plays: the app
/// holds a partial wake lock while such a stream runs and the playback isn't paused
/// (PlaybackService.usbStreaming).
fn usb_streaming(on: bool) {
    let r = with_env(|env, ctx| {
        let class = usb_class(env, ctx)?;
        env.call_static_method(&class, "streaming", "(Landroid/content/Context;Z)V", &[JValue::Object(ctx), JValue::Bool(on.into())])?;
        Ok(())
    });
    if let Err(e) = r {
        log::warn!("USB direct: telling the app the stream {}: {e:#}", if on { "started" } else { "stopped" });
    }
}

/// What the media session shows as the volume of a playback on our driver.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Shown {
    /// A level the keys and the panel can move, in percent.
    Level(u32),
    /// Full level, and nothing can move it (see [`LiveVolume::Fixed`]).
    Fixed,
}

/// Tell Kotlin the volume of what our driver plays now (the DAC's own, or the player's), or
/// that there is none (None): the media session then has the volume keys and the system's
/// volume panel drive it, or keeps them and stays at full level, or gives them back to
/// Android's own volume (PlaybackService.hardwareVolume).
fn tell_volume(shown: Option<Shown>) {
    let v = match shown {
        Some(Shown::Level(p)) => p.min(100) as i32,
        Some(Shown::Fixed) => -2,
        None => -1,
    };
    let r = with_env(|env, ctx| {
        let class = usb_class(env, ctx)?;
        env.call_static_method(&class, "hardwareVolume", "(Landroid/content/Context;I)V", &[JValue::Object(ctx), JValue::Int(v)])?;
        Ok(())
    });
    if let Err(e) = r {
        log::warn!("USB direct: telling the app the volume: {e:#}");
    }
}

/// Kotlin closes its connection to `usb_id` (ours, the duplicate, closes with the `UsbDac`).
fn usb_close(usb_id: i32) {
    let r = with_env(|env, ctx| {
        let class = usb_class(env, ctx)?;
        env.call_static_method(&class, "close", "(I)V", &[JValue::Int(usb_id)])?;
        Ok(())
    });
    if let Err(e) = r {
        log::warn!("USB direct: closing device {usb_id}: {e:#}");
    }
}

// ---------------------------------------------------------------------------------------------
// The DACs we drive ourselves: what we know of them, and the one we hold
// ---------------------------------------------------------------------------------------------

/// The DAC we hold with nothing playing on it.
struct Held {
    usb_id: i32,
    dac: UsbDac<Usbfs>,
    /// Which parking this is: the release timer only takes the DAC it was started for.
    parked: u64,
}

/// A playback on our driver, for telling it the DAC was unplugged, and for its volume.
struct Live {
    usb_id: i32,
    /// The output's uid, which the app's volume commands name it by.
    uid: String,
    failure: Arc<Mutex<Option<UserError>>>,
    unplugged: Arc<AtomicBool>,
    /// This playback's volume. Taken away when the DAC stops being this playback's
    /// (unplugged, given back during a pause, the player dropped).
    volume: Option<LiveVolume>,
}

/// The volume of a playback on our driver: what the volume keys, the system's volume panel and
/// the app's slider move. The DAC's own wherever it has one; never both.
#[derive(Clone)]
enum LiveVolume {
    /// The DAC's own volume on this playback's path (a feature unit): the samples are never
    /// touched.
    Dac {
        /// It never keeps the DAC from Android (see [`Volume`]).
        handle: Volume<Usbfs>,
        /// The DAC model ([`UsbEntry::model_key`]) the level the user sets is remembered under.
        model: String,
    },
    /// The DAC has none there (its own knob, buttons that only send volume keys to the phone,
    /// or a plain line out): the player scales the samples (see [`Playback::volume`]). At
    /// 100 % it scales nothing.
    Software {
        gain: SoftVolume,
        /// The level in percent (see [`software_gain`]), shared by every copy of this.
        percent: Arc<AtomicU32>,
        model: String,
    },
    /// The same DAC playing DoP: DSD bits can't be scaled, so they go out at full level and
    /// the controls show that, without moving.
    Fixed,
}

#[derive(Default)]
struct UsbState {
    known: HashMap<i32, Known>,
    /// Played through Android until replugged (or the app restarts): access was denied, or our
    /// driver failed on it.
    refused: HashSet<i32>,
    held: Option<Held>,
    live: Vec<Live>,
    /// Playbacks on our driver whose output was given back during a long pause
    /// ([`Player::release_output`]): the DAC isn't ours any more, but an unplug is still told
    /// to them, so Play says why it can't start.
    released: Vec<Live>,
    parkings: u64,
    /// What our driver learned of each DAC model, across plug-ins and runs.
    memory: Memory,
    /// Devices already checked for a missing kernel driver ([`give_back_orphans`]).
    orphan_checked: HashSet<i32>,
    /// Since when each DAC UsbManager lists has gone unmatched with Android's outputs (see
    /// [`listing::slots`]).
    unpaired_since: HashMap<i32, Instant>,
}

impl UsbState {
    /// The DACs we hold or play on.
    fn ours(&self) -> HashSet<i32> {
        self.held.iter().map(|h| h.usb_id).chain(self.live.iter().map(|l| l.usb_id)).collect()
    }

    /// A playback on our driver has a volume.
    fn has_volume(&self) -> bool {
        self.live.iter().any(|l| l.volume.is_some())
    }

    /// The volume of the newest playback on our driver that has one (on output `uid`, if
    /// given).
    fn volume_of(&self, uid: Option<&str>) -> Option<LiveVolume> {
        self.live.iter().rev().filter(|l| uid.is_none_or(|u| l.uid == u)).find_map(|l| l.volume.clone())
    }
}

static USB: LazyLock<Mutex<UsbState>> = LazyLock::new(Default::default);

fn usb_state() -> std::sync::MutexGuard<'static, UsbState> {
    USB.lock().unwrap_or_else(|p| p.into_inner())
}

/// Keep what our driver learns of each DAC model (its rates, its DoP rates) in `file`, so a
/// DAC plugged in again is listed with them before it is opened. The app calls this at
/// start-up; without it they are remembered only while the app runs.
pub fn remember_dacs_in(file: std::path::PathBuf) {
    usb_state().memory.set_file(file);
}

/// Play `usb_id` through Android from now until it is replugged.
fn refuse(usb_id: i32) {
    usb_state().refused.insert(usb_id);
}

/// Try our driver again on output `uid` (every USB DAC for None) after a refusal: the next
/// playback there asks Android for access again if it has none (the user may have tapped the
/// wrong answer), instead of playing through Android until the DAC is replugged.
pub fn forget_refusal(uid: Option<&str>) {
    let ids: Vec<i32> = match uid {
        None => usb_state().refused.drain().collect(),
        Some(uid) => list().unwrap_or_default().into_iter().filter(|d| d.uid == uid).filter_map(|d| d.usb.map(|u| u.usb_id)).collect(),
    };
    let mut u = usb_state();
    for id in ids {
        u.refused.remove(&id);
    }
}

/// Give a DAC back to Android: release its interfaces and let the kernel's driver have it
/// again, then close Kotlin's connection.
fn release(usb_id: i32, dac: UsbDac<Usbfs>) {
    drop(dac);
    usb_close(usb_id);
    log::info!("USB direct: DAC {usb_id} given back to Android");
}

/// The DAC we hold for `usb_id`, taken to play on. One held for another device goes back to
/// Android.
fn take_held(usb_id: i32) -> Option<UsbDac<Usbfs>> {
    let held = usb_state().held.take();
    match held {
        Some(h) if h.usb_id == usb_id && h.dac.is_connected() => Some(h.dac),
        Some(h) => {
            release(h.usb_id, h.dac);
            None
        }
        None => None,
    }
}

/// The app is about to end: give back the DAC we still hold now, rather than after
/// [`IDLE_RELEASE`]. The release timer would never get to run, and a DAC left without its
/// kernel driver has no sound card for any other app until it is replugged (or until our next
/// start finds it, see [`give_back_orphans`]).
pub fn give_back_now() {
    if release_held().is_some() {
        log::info!("USB direct: the app is closing: the DAC went back to Android at once");
    }
}

/// Give back whatever DAC we hold. Its device id, if there was one.
fn release_held() -> Option<i32> {
    let held = usb_state().held.take()?;
    let id = held.usb_id;
    release(held.usb_id, held.dac);
    Some(id)
}

/// Keep `dac` after a playback, for the next one; it goes back to Android after
/// [`IDLE_RELEASE`] if nothing picks it up.
fn park(usb_id: i32, dac: UsbDac<Usbfs>) {
    if !dac.is_connected() {
        release(usb_id, dac);
        return;
    }
    let (parked, old) = {
        let mut u = usb_state();
        u.parkings += 1;
        let parked = u.parkings;
        (parked, u.held.replace(Held { usb_id, dac, parked }))
    };
    if let Some(old) = old {
        release(old.usb_id, old.dac);
    }
    let timer = std::thread::Builder::new().name("usb-release".into()).spawn(move || {
        std::thread::sleep(IDLE_RELEASE);
        let held = {
            let mut u = usb_state();
            if u.held.as_ref().is_some_and(|h| h.parked == parked) { u.held.take() } else { None }
        };
        if let Some(h) = held {
            log::info!("USB direct: nothing played for {} s", IDLE_RELEASE.as_secs());
            release(h.usb_id, h.dac);
        }
    });
    if let Err(e) = timer {
        log::warn!("USB direct: no release timer ({e}); giving the DAC back now");
        release_held();
    }
}

/// UsbManager: a USB audio device was plugged in (`attached`), or a USB device pulled out.
#[unsafe(no_mangle)]
pub extern "system" fn Java_dev_local_hifi_UsbAudio_nativeUsbChanged(_env: JNIEnv, _class: JClass, usb_id: jint, attached: jboolean) {
    let attached = attached != 0;
    // Releasing a DAC makes JNI calls and waits on the device: not on Android's thread.
    let _ = std::thread::Builder::new().name("usb-changed".into()).spawn(move || usb_changed(usb_id, attached));
}

fn usb_changed(usb_id: i32, attached: bool) {
    log::info!("USB direct: USB device {usb_id} {}", if attached { "attached" } else { "detached" });
    let (held, volume_gone) = {
        let mut u = usb_state();
        u.refused.remove(&usb_id);
        if attached {
            (None, false)
        } else {
            u.known.remove(&usb_id);
            u.orphan_checked.remove(&usb_id);
            u.unpaired_since.remove(&usb_id);
            let mut had_volume = false;
            let st = &mut *u;
            for l in st.live.iter_mut().chain(st.released.iter_mut()).filter(|l| l.usb_id == usb_id) {
                l.failure.lock().unwrap().get_or_insert(UserError::DeviceUnplugged);
                l.unplugged.store(true, Ordering::Release);
                had_volume |= l.volume.take().is_some();
            }
            let held = if u.held.as_ref().is_some_and(|h| h.usb_id == usb_id) { u.held.take() } else { None };
            (held, had_volume && !u.has_volume())
        }
    };
    if volume_gone {
        tell_volume(None);
    }
    if let Some(h) = held {
        release(h.usb_id, h.dac);
    }
}

// ---------------------------------------------------------------------------------------------
// Devices
// ---------------------------------------------------------------------------------------------

#[derive(Debug, Clone)]
pub struct DeviceInfo {
    pub device: Device,
    pub name: String,
    pub uid: String,
    pub transport: Transport,
    pub output_channels: u32,
    /// The Android mixer's rate (or, for a bit-perfect USB device, its highest rate).
    pub nominal_rate: f64,
    /// Rates we can play at untouched: our driver's (once it has opened the DAC), else the
    /// bit-perfect ones, else just the mixer's.
    pub rates: Vec<RateRange>,
    pub is_default: bool,
    bit_perfect: Vec<BitPerfect>,
    mixer_rate: u32,
    /// The AudioDeviceInfo id to play through Android with (None while we hold the DAC).
    android_id: Option<i32>,
    /// A USB DAC our driver can play to.
    usb: Option<UsbEntry>,
    /// DSD rates our driver found the DAC can carry as DoP.
    direct_dop: Vec<u32>,
}

/// An output. Android's own outputs go by their AudioDeviceInfo id (stable while connected).
/// A USB DAC goes by its UsbManager device id, negated ([`direct_id`]): Android's ids are
/// positive, and Android's id for the DAC comes and goes as we take it and give it back,
/// while the output must stay the same one. A DAC both list is one output, with that id.
/// (The id changes when the DAC is plugged in again; its uid, the model's, doesn't: see
/// [`listing::stable_uid`].)
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Device {
    pub id: i32,
}

/// Device types worth listing, with how they connect, a name for the built-in ones, and a
/// priority for picking the default (higher wins: what the user plugged in last-ish).
fn classify(kind: i32) -> Option<(Transport, Option<&'static str>, u8)> {
    Some(match kind {
        2 => (Transport::BuiltIn, Some("Speaker"), 1),             // TYPE_BUILTIN_SPEAKER
        3 | 4 => (Transport::BuiltIn, Some("Headphones"), 3),      // TYPE_WIRED_HEADSET / HEADPHONES
        5 | 6 | 19 => (Transport::Other(kind as u32), None, 2),    // LINE_ANALOG / LINE_DIGITAL / AUX_LINE
        8 | 26 | 27 | 30 => (Transport::Bluetooth, None, 2),        // BLUETOOTH_A2DP / BLE_*
        9 | 10 | 29 => (Transport::Hdmi, None, 2),                  // HDMI / HDMI_ARC / HDMI_EARC
        11 | 12 | 22 => (Transport::Usb, None, 4),                  // USB_DEVICE / ACCESSORY / HEADSET
        13 => (Transport::Other(kind as u32), Some("Dock"), 2),
        _ => return None, // earpiece, telephony, remote submix, buses…
    })
}

/// One output as Android lists it.
struct Raw {
    id: i32,
    transport: Transport,
    name: String,
    channels: u32,
    prio: u8,
    bit_perfect: Vec<BitPerfect>,
}

/// One orphan check at a time. It opens the DAC through Kotlin, which must not overlap our
/// driver opening the same DAC to play: every playback lists the devices first (this check
/// included, waiting here for one under way), and only then opens the DAC.
static ORPHAN_CHECK: Mutex<()> = Mutex::new(());

/// Give back to Android every DAC left without its kernel driver by a process of ours that
/// died while it held it (see [`crate::usb_audio::stream::reattach_orphan`]): its sound card
/// stays gone until it is replugged otherwise. Each attached DAC is checked once: at the first
/// listing of the process, or when it is first seen after that. Only DACs we may open without
/// asking (never a permission dialog for this) and don't hold or play on. Returns the ids of
/// those given back. Failures are only logged.
fn give_back_orphans(usb: &[UsbEntry]) -> HashSet<i32> {
    let _one = ORPHAN_CHECK.lock().unwrap_or_else(|p| p.into_inner());
    let todo: Vec<&UsbEntry> = {
        let mut u = usb_state();
        let ours = u.ours();
        usb.iter()
            .filter(|e| u.orphan_checked.insert(e.usb_id))
            .filter(|e| e.permitted && e.playback && !ours.contains(&e.usb_id))
            .collect()
    };
    let mut given_back = HashSet::new();
    for e in todo {
        let name = e.name.trim();
        let r = usb_open(e.usb_id).and_then(|(fd, _)| crate::usb_audio::stream::reattach_orphan_fd(fd).map_err(anyhow::Error::from));
        usb_close(e.usb_id);
        match r {
            Ok(true) => {
                log::info!("USB direct: {name} had no kernel driver (the app was killed while it held it); given back to Android");
                given_back.insert(e.usb_id);
            }
            Ok(false) => log::debug!("USB direct: {name} has its driver"),
            Err(err) => log::debug!("USB direct: checking {name} for its kernel driver: {err:#}"),
        }
    }
    given_back
}

/// Android's outputs, and its mixer's rate.
fn android_outputs() -> Result<(Vec<Raw>, u32)> {
    with_env(|env, ctx| {
        let am = audio_manager(env, ctx)?;
        let mixer = mixer_rate(env, &am)?;
        let mut out = Vec::new();
        for d in device_objects(env, &am)? {
            let id = env.call_method(&d, "getId", "()I", &[])?.i()?;
            let kind = env.call_method(&d, "getType", "()I", &[])?.i()?;
            let Some((transport, builtin, prio)) = classify(kind) else { continue };
            let name_obj = env.call_method(&d, "getProductName", "()Ljava/lang/CharSequence;", &[])?.l()?;
            let product = java_string(env, name_obj)?;
            let counts_obj = env.call_method(&d, "getChannelCounts", "()[I", &[])?.l()?;
            let channels = int_array(env, counts_obj)?.into_iter().max().unwrap_or(2).max(2) as u32;
            let bit_perfect: Vec<BitPerfect> = if transport == Transport::Usb {
                bit_perfect_attrs(env, &am, &d)?.into_iter().map(|(b, _)| b).collect()
            } else {
                Vec::new()
            };
            let name = builtin.map(str::to_string).unwrap_or(product);
            out.push(Raw { id, transport, name, channels, prio, bit_perfect });
        }
        Ok((out, mixer))
    })
}

/// Android's names for its USB outputs (None for the others), as [`listing::slots`] takes them.
fn usb_names(raw: &[Raw]) -> Vec<Option<String>> {
    raw.iter().map(|r| (r.transport == Transport::Usb).then(|| r.name.clone())).collect()
}

fn list() -> Result<Vec<DeviceInfo>> {
    let usb = usb_devices();
    let given_back = give_back_orphans(&usb);
    let (mut raw, mut mixer) = android_outputs()?;
    // A DAC just given back: Android lists it a moment later. Wait for that (up to
    // ANDROID_BACK, once after a crash), so it comes under Android's name, which its settings
    // are kept under; failing that it is listed on its own (the same output) rather than not
    // at all.
    let until = Instant::now() + ANDROID_BACK;
    while !given_back.is_empty() && Instant::now() < until {
        let names: Vec<String> = usb_names(&raw).into_iter().flatten().collect();
        let paired = listing::pair(&names, &usb, &usb_state().known);
        if usb.iter().zip(&paired).all(|(e, p)| p.is_some() || !given_back.contains(&e.usb_id)) {
            break;
        }
        std::thread::sleep(Duration::from_millis(100));
        (raw, mixer) = android_outputs()?;
    }

    let mut u = usb_state();
    let now = Instant::now();
    for &id in &given_back {
        u.unpaired_since.insert(id, now.checked_sub(listing::UNPAIRED_SETTLE).unwrap_or(now));
    }
    let ours = u.ours();
    let settled = listing::settled(&u.unpaired_since, now);
    let (slots, pairs) = listing::slots(&usb_names(&raw), &usb, &u.known, &ours, &settled);
    listing::note_unpaired(&mut u.unpaired_since, &usb, &pairs, now);
    for &(e, a) in &pairs {
        u.known.entry(usb[e].usb_id).or_default().name = Some(raw[a].name.clone());
    }

    let mut out: Vec<(DeviceInfo, u8)> = Vec::new();
    for slot in slots {
        let r = slot.android.map(|a| &raw[a]);
        let e = slot.usb.map(|i| &usb[i]);
        let known = e.and_then(|e| u.known.get(&e.usb_id)).cloned();
        let caps = e.and_then(|e| {
            let refused = u.refused.contains(&e.usb_id);
            listing::driver_caps(e, known.as_ref(), &mut u.memory, refused)
        });
        let bit_perfect = r.map(|r| r.bit_perfect.clone()).unwrap_or_default();
        // Our driver's rates (it plays the DAC whenever it can), else Android's.
        let mut rates: Vec<RateRange> = match &caps {
            Some(c) => c.rate_ranges(),
            None => {
                let mut v: Vec<u32> = bit_perfect.iter().map(|b| b.rate).collect();
                v.sort_unstable();
                v.dedup();
                if v.is_empty() {
                    v.push(mixer);
                }
                v.iter().map(|&r| RateRange::exact(r as f64)).collect()
            }
        };
        rates.sort_by(|a, b| a.min.total_cmp(&b.min));
        let name = match (r, e) {
            (Some(r), _) => r.name.clone(),
            (None, Some(e)) => known.as_ref().and_then(|k| k.name.clone()).unwrap_or_else(|| e.name.clone()),
            (None, None) => String::new(),
        };
        let (id, uid) = match e {
            Some(e) => (direct_id(e.usb_id), listing::stable_uid(e, &usb)),
            None => (r.map_or(0, |r| r.id), format!("android:{}", r.map_or(0, |r| r.id))),
        };
        let info = DeviceInfo {
            device: Device { id },
            uid,
            name: if name.trim().is_empty() { "Audio output".into() } else { name },
            transport: r.map_or(Transport::Usb, |r| r.transport),
            output_channels: r.map_or(2, |r| r.channels),
            nominal_rate: rates.last().map_or(mixer as f64, |r| r.max),
            rates,
            is_default: false,
            bit_perfect,
            mixer_rate: mixer,
            android_id: r.map(|r| r.id),
            usb: e.cloned(),
            direct_dop: caps.map(|c| c.dop).unwrap_or_default(),
        };
        // A DAC Android doesn't list ranks as Android's USB outputs do: it stays the default
        // output while we hold it.
        out.push((info, r.map_or(4, |r| r.prio)));
    }
    drop(u);

    let best = out.iter().map(|o| o.1).max().unwrap_or(0);
    let mut seen_default = false;
    Ok(out
        .into_iter()
        .map(|(mut info, prio)| {
            info.is_default = !seen_default && prio == best;
            seen_default |= info.is_default;
            info
        })
        .collect())
}

pub fn output_devices() -> Result<Vec<DeviceInfo>> {
    list()
}

/// DoP through Android: the bit-perfect mixer at `dsd_rate / 16` in an integer format of ≥ 24 bits.
fn android_dop(info: &DeviceInfo, dsd_rate: u32) -> bool {
    info.bit_perfect
        .iter()
        .any(|b| b.rate == dsd_rate / 16 && matches!(b.encoding, ENCODING_PCM_32BIT | ENCODING_PCM_24BIT_PACKED))
}

impl Device {
    pub fn default_output() -> Result<Self> {
        list()?.into_iter().find(|d| d.is_default).map(|d| d.device).ok_or_else(|| UserError::NoDevice.into())
    }

    pub fn info(&self) -> Result<DeviceInfo> {
        list()?.into_iter().find(|d| d.device == *self).ok_or_else(|| UserError::DeviceNotFound.into())
    }

    /// DoP at `dsd_rate`: through our driver (as far as it knows the DAC yet), or through
    /// Android's bit-perfect mixer.
    pub fn supports_dop(&self, dsd_rate: u32) -> bool {
        self.info().is_ok_and(|i| i.direct_dop.contains(&dsd_rate) || android_dop(&i, dsd_rate))
    }
}

// ---------------------------------------------------------------------------------------------
// Playback
// ---------------------------------------------------------------------------------------------

/// What the AAudio callback, or our USB streaming thread, reads.
struct IoContext {
    playback: Playback,
    format: OutFormat,
    channels: usize,
}

/// Where the samples go.
enum Out {
    /// An AAudio stream on Android's output `android_id`.
    Android { stream: AudioStream, android_id: i32, bit_perfect: bool },
    /// Our own driver.
    Usb(UsbOut),
}

/// A stream on a DAC we drive ourselves.
struct UsbOut {
    usb_id: i32,
    dac: Option<UsbDac<Usbfs>>,
    stream: Arc<StreamSlot>,
}

/// The stream, shared with the thread that logs its counters (which never drops it).
struct StreamSlot {
    stream: Mutex<Option<UsbStream>>,
    stopped: Condvar,
}

impl UsbOut {
    /// Stop the stream (its thread is joined: nothing reads the playback state after this)
    /// and keep the DAC for the next playback.
    fn stop(&mut self) {
        let stream = self.stream.stream.lock().unwrap_or_else(|p| p.into_inner()).take();
        self.stream.stopped.notify_all();
        if let Some(s) = stream {
            log_stats("stream stopped", &s);
            drop(s);
            usb_streaming(false);
        }
        if let Some(dac) = self.dac.take() {
            park(self.usb_id, dac);
        }
    }
}

fn log_stats(when: &str, s: &UsbStream) {
    let st = s.stats();
    log::info!(
        "USB direct stats ({when}): {} frames, {} underruns, {} packet errors, {} failed transfers, feedback {}, {} µs queued",
        st.frames,
        st.underruns,
        st.packet_errors,
        st.urb_errors,
        st.feedback_hz.map_or("none".to_string(), |hz| format!("{hz:.3} Hz")),
        st.queued_us,
    );
}

/// Log the stream's counters every [`STATS_EVERY`] until it is stopped.
fn watch_stats(slot: Arc<StreamSlot>) {
    let _ = std::thread::Builder::new().name("usb-stats".into()).spawn(move || {
        let mut g = slot.stream.lock().unwrap_or_else(|p| p.into_inner());
        let mut said_stopped = false;
        loop {
            g = slot.stopped.wait_timeout_while(g, STATS_EVERY, |s| s.is_some()).unwrap_or_else(|p| p.into_inner()).0;
            match g.as_ref() {
                None => return,
                Some(s) if s.is_running() => log_stats("playing", s),
                Some(s) if !said_stopped => {
                    said_stopped = true;
                    log_stats("stream died", s);
                }
                Some(_) => {}
            }
        }
    });
}

pub struct Player {
    device: Device,
    // Field order = drop order: the output (and its callback) goes before the state it reads.
    out: Out,
    io: Box<IoContext>,
    failure: Arc<Mutex<Option<UserError>>>,
    /// UsbManager said the DAC was unplugged: pause at the next look.
    unplugged: Arc<AtomicBool>,
    /// The output was given back during a long pause ([`Player::release_output`]).
    released: bool,
    pub path: SignalPath,
}

impl Deref for Player {
    type Target = Playback;
    fn deref(&self) -> &Playback {
        &self.io.playback
    }
}

// SAFETY: AudioStream is a handle to a thread-safe AAudio stream; `io` is only read by the
// callback (or the USB streaming thread) through its own pointer.
unsafe impl Send for Player {}
unsafe impl Sync for Player {}

/// Why our driver isn't playing.
enum Direct {
    /// Tell the listener (as for any output that refuses).
    Tell(anyhow::Error),
    /// Play through Android instead. `claimed`: we took the DAC from Android (and have given
    /// it back), so Android needs a moment to list it again.
    Fallback { why: String, claimed: bool },
}

/// A refusal while starting a stream, as the listener is told it; None: an error of our
/// driver, so play through Android instead.
fn start_refusal(e: &UsbAudioError, name: &str, want: Want) -> Option<anyhow::Error> {
    use UsbAudioError::*;
    let khz = |hz: u32| hz as f64 / 1000.0;
    Some(match *e {
        DeviceGone => UserError::DeviceUnplugged.into(),
        Busy { .. } => UserError::DeviceBusy.into(),
        // (Interrupted: the handle can't start streams any more; the next playback opens the
        // DAC again.)
        Stalled | Interrupted => UserError::DeviceStalled.into(),
        RateUnsupported { rate } | RateNotAccepted { rate, got: None } => UserError::RateRefused { khz: khz(rate) }.into(),
        RateNotAccepted { rate, got: Some(got) } => UserError::RateStuck { khz: khz(rate), current: khz(got) }.into(),
        NoAlt { .. } | PacketTooSmall { .. } | MultichannelOnly { .. } | BadInterval(_) if want.dop => {
            output::dop_error(name, want.rate * 16)
        }
        NoAlt { .. } | PacketTooSmall { .. } | MultichannelOnly { .. } | BadInterval(_) => UserError::FormatRefused.into(),
        _ => return None,
    })
}

/// The stream died while playing.
fn stream_failure(e: UsbAudioError) -> UserError {
    match e {
        UsbAudioError::DeviceGone => UserError::DeviceUnplugged,
        // Killed under us (the phone slept): the DAC is there but must be opened again.
        UsbAudioError::Stalled | UsbAudioError::Interrupted => UserError::DeviceStalled,
        e => UserError::OutputFailed { detail: e.to_string() },
    }
}

fn log_descriptors(raw: &[u8]) {
    let hex: String = raw.iter().map(|b| format!("{b:02x}")).collect();
    // (A logcat line holds about 4 kB.)
    let parts: Vec<&[u8]> = hex.as_bytes().chunks(2048).collect();
    for (i, p) in parts.iter().enumerate() {
        log::info!("USB direct: descriptors {}/{}: {}", i + 1, parts.len(), std::str::from_utf8(p).unwrap_or(""));
    }
}

/// Open the DAC and take it from Android, and find out its rates.
fn open_dac(usb: &UsbEntry, name: &str) -> Result<UsbDac<Usbfs>, Direct> {
    let usb_id = usb.usb_id;
    let (fd, raw) = usb_open(usb_id).map_err(|e| Direct::Fallback { why: format!("opening {name}: {e:#}"), claimed: false })?;
    log::info!(
        "USB direct: opened {name} ({:04x}:{:04x}, {} {}), {} bytes of descriptors",
        usb.vendor,
        usb.product,
        usb.maker,
        usb.name,
        raw.len()
    );
    log_descriptors(&raw);
    let dac = match UsbDac::<Usbfs>::open(fd) {
        Ok(d) => d,
        Err(e) => {
            usb_close(usb_id);
            return Err(match e {
                UsbAudioError::DeviceGone => Direct::Tell(UserError::DeviceUnplugged.into()),
                UsbAudioError::Busy { .. } => Direct::Tell(UserError::DeviceBusy.into()),
                e => Direct::Fallback { why: format!("our driver can't take {name}: {e}"), claimed: true },
            });
        }
    };
    let ranges = match dac.rates() {
        Ok(r) => r,
        Err(e) => {
            release(usb_id, dac);
            return Err(match e {
                UsbAudioError::DeviceGone => Direct::Tell(UserError::DeviceUnplugged.into()),
                e => Direct::Fallback { why: format!("asking {name} for its rates: {e}"), claimed: true },
            });
        }
    };
    let rates = rate_ranges(&ranges);
    let dop: Vec<u32> =
        [1, 2, 4, 8].into_iter().map(|m| crate::dsd::DSD64 * m).filter(|&r| dac.supports_dop(r).unwrap_or(false)).collect();
    log::info!(
        "USB direct: {name}: {:?}, {:?} speed, rates {}, DoP {}",
        dac.function().uac,
        dac.speed(),
        if rates.is_empty() { "none".to_string() } else { output::format_rates(&rates) },
        if dop.is_empty() { "none".to_string() } else { dop.iter().map(|&r| crate::dsd::dsd_name(r)).collect::<Vec<_>>().join(", ") },
    );
    if rates.is_empty() {
        release(usb_id, dac);
        return Err(Direct::Fallback { why: format!("{name} lists no stereo PCM rate our driver can play"), claimed: true });
    }
    let caps = Caps::new(&rates, &dop);
    let mut u = usb_state();
    u.known.entry(usb_id).or_default().caps = Some(caps.clone());
    u.memory.learn(&usb.model_key(), caps);
    drop(u);
    Ok(dac)
}

/// Play on `usb` with our own driver.
fn start_direct(device: &Device, info: &DeviceInfo, usb: &UsbEntry, track: &Arc<Track>, opts: &PlayOptions) -> Result<Player, Direct> {
    let name = info.name.trim().to_string();
    let usb_id = usb.usb_id;
    let dac = match take_held(usb_id) {
        Some(dac) => dac,
        None => {
            if !usb.permitted {
                log::info!("USB direct: asking for access to {name}");
                match usb_request_permission(usb_id, PERMISSION_WAIT) {
                    Some(true) => log::info!("USB direct: access to {name} allowed"),
                    Some(false) => {
                        refuse(usb_id);
                        return Err(Direct::Fallback { why: format!("access to {name} denied"), claimed: false });
                    }
                    None => {
                        refuse(usb_id);
                        return Err(Direct::Fallback { why: format!("no answer to the access request for {name}"), claimed: false });
                    }
                }
            }
            match open_dac(usb, &name) {
                Ok(dac) => dac,
                Err(e) => {
                    if matches!(e, Direct::Fallback { .. }) {
                        refuse(usb_id);
                    }
                    return Err(e);
                }
            }
        }
    };
    match play_direct(device, &name, usb, &info.uid, &dac, track, opts) {
        Ok(mut p) => {
            if let Out::Usb(u) = &mut p.out {
                u.dac = Some(dac);
            }
            Ok(p)
        }
        Err(Direct::Tell(e)) => {
            // The DAC can't play this, but stays ours for what comes next.
            park(usb_id, dac);
            Err(Direct::Tell(e))
        }
        Err(Direct::Fallback { why, .. }) => {
            refuse(usb_id);
            release(usb_id, dac);
            Err(Direct::Fallback { why, claimed: true })
        }
    }
}

/// Plan the playback for what the DAC plays and start a stream on it. The returned player
/// has no DAC yet: the caller puts it in.
fn play_direct(
    device: &Device,
    name: &str,
    usb: &UsbEntry,
    uid: &str,
    dac: &UsbDac<Usbfs>,
    track: &Arc<Track>,
    opts: &PlayOptions,
) -> Result<Player, Direct> {
    let usb_id = usb.usb_id;
    let tell = |e: anyhow::Error| Direct::Tell(e);
    let ranges = dac.rates().map_err(|e| match e {
        UsbAudioError::DeviceGone => Direct::Tell(UserError::DeviceUnplugged.into()),
        e => Direct::Fallback { why: format!("asking {name} for its rates: {e}"), claimed: true },
    })?;
    let rates = rate_ranges(&ranges);
    if rates.is_empty() {
        return Err(Direct::Fallback { why: format!("{name} lists no stereo PCM rate our driver can play"), claimed: true });
    }
    let dop_ok = output::wire_dsd_rate(track, opts).is_some_and(|r| dac.supports_dop(r).unwrap_or(false));
    let opts_eff = PlayOptions { exclusive: true, ..opts.clone() };
    let plan = output::plan(track, &opts_eff, &rates, name, dop_ok, &crate::channels::default_layout(2)).map_err(tell)?;
    if let Some(out) = opts.dsp.dsd_out.filter(|_| plan.encode.is_none() && !track.is_dop()) {
        log::info!(
            "USB direct: {} asked for, PCM planned ({} Hz source, DoP at {} Hz {})",
            crate::dsd::dsd_name(out.rate.hz()),
            track.sample_rate,
            out.rate.wire_rate(),
            if dop_ok { "possible" } else { "not possible" },
        );
    }
    let rate = plan.target.round() as u32;
    let source_bits = if plan.dop {
        24
    } else if plan.processing {
        32
    } else {
        track.significant_bits().unwrap_or(24)
    };
    let want = Want { rate, source_bits, dop: plan.dop };
    let refusal = |e: UsbAudioError| match start_refusal(&e, name, want) {
        Some(err) => Direct::Tell(err),
        None => Direct::Fallback { why: format!("starting {name} at {rate} Hz: {e}"), claimed: true },
    };
    let format = dac.out_format(want).map_err(refusal)?;

    let channels = 2usize;
    let playback = Playback::new(track.clone(), &opts_eff, &plan, rate as f64).map_err(tell)?;
    // The player's own volume as the listener left it for this DAC model, in place before the
    // first sample goes out: never a moment louder than that. (Only a DAC found without a
    // volume of its own was ever given one; any other starts at full level, untouched.)
    let model = usb.model_key();
    let software = usb_state().memory.software_volume(&model).map(|p| p.min(100));
    if let Some(p) = software {
        playback.start_at_volume(software_gain(p));
    }
    let io = Box::new(IoContext { playback, format, channels });
    let io_addr = &*io as *const IoContext as usize;
    let failure = Arc::new(Mutex::new(None));
    let render: Render = Box::new(move |data: &mut [u8], _frames: usize, fill: Fill| {
        // SAFETY: `io` is boxed and outlives the stream: the player stops the stream (joining
        // its thread) before `io` drops. `data` holds whole frames in `format`.
        let io = unsafe { &*(io_addr as *const IoContext) };
        let buffers = &mut [OutBuf { data, channels: io.channels, format: io.format }];
        match fill {
            // The lead-in while the DAC locks: silence (DoP idle under the markers), the
            // music untouched.
            Fill::Idle => io.playback.shared().render_idle(buffers),
            Fill::Audio => {
                io.playback.shared().render(buffers);
            }
        }
    });
    let on_error: OnError = {
        let failure = failure.clone();
        Box::new(move |e: UsbAudioError| {
            *failure.lock().unwrap() = Some(stream_failure(e));
            // SAFETY: as above (this runs on the streaming thread, before it ends).
            unsafe { &*(io_addr as *const IoContext) }.playback.set_paused(true);
        })
    };
    let stream = dac.start(want, render, on_error).map_err(refusal)?;
    if stream.out_format() != format {
        drop(stream);
        return Err(Direct::Fallback { why: format!("{name}: the stream took another sample format than planned"), claimed: true });
    }
    let si = stream.info().clone();
    log::info!(
        "USB direct: playing on {name}: {} Hz, {} bits in {} bytes, alt {} of interface {}, {:?} speed, {:?} feedback, {} URBs × {} packets, {} µs queued, {} frames of lead-in{}",
        si.rate,
        si.bit_resolution,
        si.subslot_bytes,
        si.alt_setting,
        si.interface,
        si.speed,
        si.feedback,
        si.urbs,
        si.packets_per_urb,
        si.queued_us,
        si.lead_in_frames,
        if plan.dop { ", DoP" } else { "" },
    );
    let physical = StreamFormat {
        sample_rate: rate as f64,
        bits: u32::from(si.bit_resolution),
        float: false,
        channels: channels as u32,
        non_mixable: true,
    };
    let path = output::signal_path(track, &opts_eff, &plan, rate as f64, Some(physical), format, true, Transport::Usb);
    let (volume, shown) = live_volume(dac, &si, name, &model, &io.playback, software);
    let slot = Arc::new(StreamSlot { stream: Mutex::new(Some(stream)), stopped: Condvar::new() });
    watch_stats(slot.clone());
    // (Matched by the one in UsbOut::stop, which the player's drop always runs.)
    usb_streaming(true);
    let unplugged = Arc::new(AtomicBool::new(false));
    usb_state().live.push(Live {
        usb_id,
        uid: uid.to_string(),
        failure: failure.clone(),
        unplugged: unplugged.clone(),
        volume: Some(volume),
    });
    tell_volume(Some(shown));
    Ok(Player {
        device: device.clone(),
        out: Out::Usb(UsbOut { usb_id, dac: None, stream: slot }),
        io,
        failure,
        unplugged,
        released: false,
        path,
    })
}

/// The volume of the stream just started, and what the media session is to show for it: the
/// DAC's own where it has one on this path; else the player's (`software`: the level the
/// listener last left it at for this DAC model, which `playback` was started at; None = never
/// set, so full level and nothing scaled); else, for DoP, none that can move.
fn live_volume(
    dac: &UsbDac<Usbfs>,
    si: &StreamInfo,
    name: &str,
    model: &str,
    playback: &Playback,
    software: Option<u32>,
) -> (LiveVolume, Shown) {
    let gain = playback.volume();
    if let Some((volume, level)) = dac_volume(dac, si, name, model) {
        // The DAC's own always wins, and the two never run together: whatever level the
        // player's was started at (a DAC that had none when it was last here), it lets go.
        if let Some(g) = gain.as_ref().filter(|_| software.is_some_and(|p| p < 100)) {
            g.set(1.0);
            log::info!("USB direct: {name} has a volume of its own now: the player's goes back to 100 %");
        }
        return (volume, Shown::Level(level));
    }
    match gain {
        Some(gain) => {
            let percent = software.unwrap_or(100);
            if percent < 100 {
                let db = 20.0 * f64::from(gain.gain().max(1e-9)).log10();
                log::info!("USB direct: the player's volume at {percent} % ({db:.1} dB), as last set for {name}: the samples are scaled");
            } else {
                log::info!("USB direct: the player's volume at 100 %: nothing is scaled");
            }
            (LiveVolume::Software { gain, percent: Arc::new(AtomicU32::new(percent)), model: model.to_string() }, Shown::Level(percent))
        }
        None => {
            log::info!("USB direct: DSD bits can't be scaled: this plays at full level, with no volume from the player");
            (LiveVolume::Fixed, Shown::Fixed)
        }
    }
}

/// The DAC's own volume on the path of the stream just started (see
/// [`crate::usb_audio::volume`]), with its level in percent. If the user has set a level for
/// this DAC model through the app before, the DAC is set to it; otherwise its level is left as
/// it is. None when the DAC has no volume of its own there.
fn dac_volume(dac: &UsbDac<Usbfs>, si: &StreamInfo, name: &str, model: &str) -> Option<(LiveVolume, u32)> {
    let handle = match dac.volume(si.interface, si.alt_setting) {
        Ok(Some(h)) => h,
        Ok(None) => {
            log::info!("USB direct: {name} has no volume of its own on this path");
            return None;
        }
        Err(e) => {
            log::warn!("USB direct: looking for {name}'s own volume: {e}");
            return None;
        }
    };
    let remembered = usb_state().memory.volume(model);
    let level = match remembered {
        Some(p) => {
            // (Only when it differs: most tracks start with the DAC already there.)
            if handle.raw().ok() != Some(handle.scale().raw(p))
                && let Err(e) = handle.set(p)
            {
                log::warn!("USB direct: setting {name}'s own volume to {p} %: {e}");
            }
            p
        }
        None => match handle.get() {
            Ok(p) => p,
            Err(e) => {
                log::warn!("USB direct: reading {name}'s own volume: {e}");
                return None;
            }
        },
    };
    let db = volume_to_db(handle.scale().raw(level)).map_or("silence".to_string(), |d| format!("{d:.1} dB"));
    log::info!(
        "USB direct: {name}'s own volume at {level} % ({db}){}",
        if remembered.is_some() { ", as last set for it" } else { ", as found" }
    );
    Some((LiveVolume::Dac { handle, model: model.to_string() }, level))
}

/// Write the remembered volume levels out a moment after the last change (a held volume key
/// changes the level many times a second), and at the end of a playback.
fn save_volume_soon() {
    static PENDING: AtomicBool = AtomicBool::new(false);
    if PENDING.swap(true, Ordering::AcqRel) {
        return;
    }
    let spawned = std::thread::Builder::new().name("usb-volume-save".into()).spawn(|| {
        std::thread::sleep(VOLUME_SAVE_AFTER);
        PENDING.store(false, Ordering::Release);
        usb_state().memory.save();
    });
    if spawned.is_err() {
        PENDING.store(false, Ordering::Release);
        usb_state().memory.save();
    }
}

/// Set the volume of the newest playback on our driver that has one (on output `uid`, if
/// given) to `percent`, and remember it for the DAC model: the DAC's own, or the player's.
/// The volume set, or None when there is none to set (also DoP's fixed one) or the DAC refused.
fn set_volume(uid: Option<&str>, percent: u32) -> Option<LiveVolume> {
    let percent = percent.min(100);
    let volume = usb_state().volume_of(uid)?;
    match &volume {
        LiveVolume::Dac { handle, model } => {
            if let Err(e) = handle.set(percent) {
                log::warn!("USB direct: setting the DAC's own volume to {percent} %: {e}");
                return None;
            }
            if usb_state().memory.set_volume(model, percent) {
                save_volume_soon();
            }
        }
        LiveVolume::Software { gain, percent: level, model } => {
            gain.set(software_gain(percent));
            level.store(percent, Ordering::Release);
            if usb_state().memory.set_software_volume(model, percent) {
                let db = if percent == 0 { "silence".to_string() } else { format!("{:.1} dB", 20.0 * f64::from(gain.gain()).log10()) };
                log::info!("USB direct: the player's volume at {percent} % ({db})");
                save_volume_soon();
            }
        }
        LiveVolume::Fixed => return None,
    }
    Some(volume)
}

/// The level a volume stands at now, as the app and the media session show it.
fn level_of(volume: &LiveVolume) -> Option<OutputVolume> {
    Some(match volume {
        LiveVolume::Dac { handle, .. } => OutputVolume {
            percent: handle.get().inspect_err(|e| log::debug!("USB direct: reading the DAC's own volume: {e}")).ok()?,
            kind: VolumeKind::Device,
        },
        LiveVolume::Software { percent, .. } => OutputVolume { percent: percent.load(Ordering::Acquire), kind: VolumeKind::Software },
        LiveVolume::Fixed => OutputVolume { percent: 100, kind: VolumeKind::Fixed },
    })
}

/// The volume of output `uid` while our driver plays on it: the DAC's own where it has one
/// (the samples stay untouched), else the player's software volume (which scales them below
/// 100 %), else, for DoP on such a DAC, full level that can't be changed. None for any other
/// output.
pub fn output_volume(uid: &str) -> Option<OutputVolume> {
    let volume = usb_state().volume_of(Some(uid))?;
    level_of(&volume)
}

/// Set the volume of output `uid` (see [`output_volume`]) from the app; the media session
/// follows. False when there is none to set.
pub fn set_output_volume(uid: &str, percent: u32) -> bool {
    let Some(volume) = set_volume(Some(uid), percent) else { return false };
    tell_volume(Some(Shown::Level(level_of(&volume).map_or(percent.min(100), |v| v.percent))));
    true
}

/// The latest level the media session asked for (the volume keys, the system's volume panel),
/// and whether a thread is applying it: the requests are applied in turn, the last one winning,
/// off Android's main thread (each is a control transfer to the DAC).
static SYSTEM_VOLUME: Mutex<(Option<u32>, bool)> = Mutex::new((None, false));

/// PlaybackService: the volume keys or the system's volume panel set the volume (the DAC's own,
/// or the player's) to `percent`. (Not told back: the session already shows it.)
#[unsafe(no_mangle)]
pub extern "system" fn Java_dev_local_hifi_PlaybackService_nativeSetVolume(_env: JNIEnv, _class: JClass, percent: jint) {
    let mut g = SYSTEM_VOLUME.lock().unwrap_or_else(|p| p.into_inner());
    g.0 = Some(percent.clamp(0, 100) as u32);
    if g.1 {
        return;
    }
    g.1 = true;
    let spawned = std::thread::Builder::new().name("usb-volume".into()).spawn(|| {
        loop {
            let next = {
                let mut g = SYSTEM_VOLUME.lock().unwrap_or_else(|p| p.into_inner());
                match g.0.take() {
                    Some(p) => p,
                    None => {
                        g.1 = false;
                        return;
                    }
                }
            };
            set_volume(None, next);
        }
    });
    if let Err(e) = spawned {
        g.1 = false;
        log::warn!("USB direct: no thread for the volume ({e})");
    }
}

impl Player {
    pub fn start(device: Device, track: Arc<Track>, opts: &PlayOptions) -> Result<Self> {
        let info = device.info()?;
        let mut claimed = false;
        if let Some(usb) = info.usb.clone().filter(|_| opts.exclusive) {
            let refused = usb_state().refused.contains(&usb.usb_id);
            if refused {
                log::info!("USB direct: {} plays through Android until it is plugged in again", info.name.trim());
            } else {
                match start_direct(&device, &info, &usb, &track, opts) {
                    Ok(p) => return Ok(p),
                    Err(Direct::Tell(e)) => {
                        // (The app may try again another way, e.g. PCM after DSD output: the
                        // log keeps why this one didn't start.)
                        log::warn!("USB direct: {} refused this playback: {e:#}", info.name.trim());
                        return Err(e);
                    }
                    Err(Direct::Fallback { why, claimed: c }) => {
                        log::warn!("USB direct: {why}; playing through Android instead");
                        claimed = c;
                    }
                }
            }
        }
        // Through Android, which must have the DAC: give back the one we hold (another
        // output's, or this one with the switch off), and wait for Android to list it again.
        let released = release_held();
        let ours = info.usb.as_ref().is_some_and(|u| released == Some(u.usb_id));
        let info = if claimed || ours || info.android_id.is_none() { android_again(&device, &info.name)? } else { info };
        let android_id = info.android_id.ok_or(UserError::DeviceNotFound)?;
        Self::start_android(device, info, android_id, track, opts)
    }

    fn start_android(device: Device, info: DeviceInfo, android_id: i32, track: Arc<Track>, opts: &PlayOptions) -> Result<Self> {
        let dop_ok = output::wire_dsd_rate(&track, opts).is_some_and(|r| android_dop(&info, r));
        let bit_perfect_on = opts.exclusive && !info.bit_perfect.is_empty();
        let mut bp_rates: Vec<u32> = info.bit_perfect.iter().map(|b| b.rate).collect();
        bp_rates.sort_unstable();
        bp_rates.dedup();
        let rates: Vec<RateRange> = if bit_perfect_on {
            bp_rates.iter().map(|&r| RateRange::exact(r as f64)).collect()
        } else {
            vec![RateRange::exact(info.mixer_rate as f64)]
        };
        let opts_eff = PlayOptions { exclusive: bit_perfect_on, ..opts.clone() };
        let plan = output::plan(&track, &opts_eff, &rates, &info.name, dop_ok, &crate::channels::default_layout(2))?;
        let target = plan.target as u32;

        // The bit-perfect format at the target rate: integer first, ≥24-bit for DoP.
        let chosen = bit_perfect_on
            .then(|| {
                let mut c: Vec<BitPerfect> = info
                    .bit_perfect
                    .iter()
                    .copied()
                    .filter(|b| b.rate == target)
                    .filter(|b| !plan.dop || matches!(b.encoding, ENCODING_PCM_32BIT | ENCODING_PCM_24BIT_PACKED))
                    .collect();
                c.sort_by_key(|b| b.rank());
                c.first().copied()
            })
            .flatten();
        let bit_perfect = match chosen {
            Some(bp) => prefer_bit_perfect(android_id, bp).unwrap_or_else(|e| {
                log::warn!("bit-perfect mixer: {e:#}");
                false
            }),
            None => false,
        };
        if plan.dop && !bit_perfect {
            return Err(output::dop_error(&info.name, (plan.target * 16.0).round() as u32));
        }
        let (format, aaudio_format, bits) = match chosen.filter(|_| bit_perfect) {
            Some(bp) => bp.out_format().unwrap(),
            None => (OutFormat::F32, i32::from(AudioFormat::PCM_Float), 32),
        };
        // Without the bit-perfect mixer the stream runs at the mixer's rate.
        let (plan, rate) = if bit_perfect || !bit_perfect_on {
            (plan, target)
        } else {
            let p = output::plan(&track, &PlayOptions { exclusive: false, ..opts.clone() }, &[RateRange::exact(info.mixer_rate as f64)], &info.name, false, &crate::channels::default_layout(2))?;
            (p, info.mixer_rate)
        };

        let channels = 2usize;
        let playback = Playback::new(track.clone(), opts, &plan, rate as f64)?;
        let io = Box::new(IoContext { playback, format, channels });
        let io_addr = &*io as *const IoContext as usize;
        let failure = Arc::new(Mutex::new(None));
        let stream = {
            let failure = failure.clone();
            let result = AudioStreamBuilder::new()
                .map_err(|e| anyhow!("AAudio: {e}"))?
                .direction(AudioDirection::Output)
                .device_id(android_id)
                .sample_rate(rate as i32)
                .channel_count(channels as i32)
                .format(AudioFormat::from(aaudio_format))
                .sharing_mode(AudioSharingMode::Shared)
                .performance_mode(AudioPerformanceMode::None)
                .usage(AudioUsage::Media)
                .content_type(AudioContentType::Music)
                .data_callback(Box::new(move |_s, data, frames| {
                    // SAFETY: `io` is boxed and outlives the stream (field order); AAudio
                    // hands a buffer of `frames` frames in the stream's format.
                    let io = unsafe { &*(io_addr as *const IoContext) };
                    let len = frames.max(0) as usize * io.channels * io.format.bytes();
                    let bytes = unsafe { std::slice::from_raw_parts_mut(data as *mut u8, len) };
                    io.playback.shared().render(&mut [OutBuf { data: bytes, channels: io.channels, format: io.format }]);
                    AudioCallbackResult::Continue
                }))
                .error_callback(Box::new(move |_s, e| {
                    let msg = if e == AudioError::Disconnected { UserError::DeviceUnplugged } else { UserError::OutputFailed { detail: e.to_string() } };
                    *failure.lock().unwrap() = Some(msg);
                    // SAFETY: as above.
                    unsafe { &*(io_addr as *const IoContext) }.playback.set_paused(true);
                }))
                .open_stream();
            match result {
                Ok(s) => s,
                Err(e) => {
                    if bit_perfect {
                        clear_bit_perfect(android_id);
                    }
                    bail!(UserError::OpenFailed { device: info.name.trim().to_string(), detail: e.to_string() });
                }
            }
        };
        let got = stream.sample_rate() as u32;
        if got != rate || i32::from(stream.format()) != aaudio_format {
            if bit_perfect {
                clear_bit_perfect(android_id);
            }
            bail!(UserError::OtherFormat { device: info.name.trim().to_string(), khz: got as f64 / 1000.0 });
        }
        let physical = StreamFormat {
            sample_rate: rate as f64,
            bits,
            float: format == OutFormat::F32,
            channels: channels as u32,
            non_mixable: bit_perfect,
        };
        let path = output::signal_path(&track, opts, &plan, rate as f64, Some(physical), format, bit_perfect, info.transport);
        stream.request_start().map_err(|e| anyhow!("AAudio start: {e}")).context("starting output")?;
        Ok(Self {
            device,
            out: Out::Android { stream, android_id, bit_perfect },
            io,
            failure,
            unplugged: Arc::new(AtomicBool::new(false)),
            released: false,
            path,
        })
    }

    pub fn device(&self) -> Device {
        self.device.clone()
    }

    /// The device went away (unplugged) or the stream failed mid-stream; playback is paused.
    pub fn output_error(&self) -> Option<UserError> {
        if self.unplugged.swap(false, Ordering::AcqRel) {
            self.io.playback.set_paused(true);
        }
        self.failure.lock().unwrap().clone()
    }

    /// A long pause on our own driver: give the DAC back to Android (other apps' sound goes
    /// to it again, and no stream of silence runs on with no wake lock), keeping the playback
    /// itself — the track, the position, paused. The stream stops and the DAC is parked as at
    /// the end of a playback, so it goes back to Android after [`IDLE_RELEASE`] unless a new
    /// playback takes it first. The player plays no more after this: Play has to start the
    /// track anew where it stands. True if it was released now; false for any other output,
    /// one that failed, or one released already.
    pub fn release_output(&mut self) -> bool {
        let Out::Usb(u) = &mut self.out else { return false };
        if self.released || self.failure.lock().unwrap().is_some() || self.unplugged.load(Ordering::Acquire) {
            return false;
        }
        // (Paused already, as the caller saw it: nothing sounds, so nothing to fade.)
        self.io.playback.set_paused(true);
        let volume_gone = {
            let mut st = usb_state();
            let mut had_volume = false;
            if let Some(i) = st.live.iter().position(|l| Arc::ptr_eq(&l.failure, &self.failure)) {
                let mut l = st.live.remove(i);
                had_volume = l.volume.take().is_some();
                st.released.push(l);
            }
            st.memory.save();
            had_volume && !st.has_volume()
        };
        if volume_gone {
            tell_volume(None);
        }
        log::info!("USB direct: paused a long while: the stream stops, the DAC goes back to Android in {} s", IDLE_RELEASE.as_secs());
        u.stop();
        self.released = true;
        true
    }

    /// The output was given back during a long pause ([`Player::release_output`]).
    pub fn output_released(&self) -> bool {
        self.released
    }
}

/// `device` as Android lists it again after we gave the DAC back (up to [`ANDROID_BACK`]).
fn android_again(device: &Device, name: &str) -> Result<DeviceInfo> {
    let until = Instant::now() + ANDROID_BACK;
    loop {
        match device.info() {
            Ok(i) if i.android_id.is_some() => return Ok(i),
            Err(e) if Instant::now() >= until => return Err(e),
            _ if Instant::now() >= until => {
                bail!(UserError::OpenFailed { device: name.trim().to_string(), detail: "Android hasn't taken the DAC back yet".into() })
            }
            _ => std::thread::sleep(Duration::from_millis(100)),
        }
    }
}

impl Drop for Player {
    fn drop(&mut self) {
        match &mut self.out {
            Out::Android { stream, android_id, bit_perfect } => {
                let _ = stream.request_stop();
                if *bit_perfect {
                    clear_bit_perfect(*android_id);
                }
                // Then the stream closes (its field drops first), then `io` joins the render thread.
            }
            Out::Usb(u) => {
                let volume_gone = {
                    let mut st = usb_state();
                    let had_volume = st.live.iter().any(|l| Arc::ptr_eq(&l.failure, &self.failure) && l.volume.is_some());
                    st.live.retain(|l| !Arc::ptr_eq(&l.failure, &self.failure));
                    st.released.retain(|l| !Arc::ptr_eq(&l.failure, &self.failure));
                    st.memory.save();
                    had_volume && !st.has_volume()
                };
                // (The next track's stream, if one follows, tells it again: the app waits a
                // moment before giving the keys back to Android's volume.)
                if volume_gone {
                    tell_volume(None);
                }
                // The stream stops here, before `io` drops (after a release it is gone
                // already, and the DAC parked: nothing left to do).
                u.stop();
            }
        }
    }
}
