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
//! - **Native rate** (speaker, wired headphones, line out, dock): a plain AAudio stream at the
//!   track's own rate in 24 bits, which hi-fi phones and players pass to their DAC at that rate.
//!   Kept only where Android confirms the output runs at the track's rate (Android 14+), or,
//!   in the user's "Always" mode, also where it can't say. See [`crate::native_rate`]; the
//!   stream is opened raw ([`aaudio`]) for the getters that prove it. Anything else falls back
//!   to the mixer path below, as before.
//! - **Everything else** (speaker, wired, Bluetooth, older Android): the Android mixer, at its
//!   own rate; we resample to it ourselves rather than leave it to Android.

mod aaudio;

use std::collections::{HashMap, HashSet};
use std::ops::Deref;
use std::os::fd::{FromRawFd, OwnedFd};
use std::sync::atomic::{AtomicBool, AtomicU8, AtomicU32, AtomicUsize, Ordering};
use std::sync::{Arc, Condvar, LazyLock, Mutex, OnceLock};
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
use crate::native_feed::NativeFeed;
use crate::dsp::Upsample;
use crate::native_rate::{self, Asked, Decision, Format, Got, Hardware, Mode, NativeRate};
use crate::output::{self, NativeWire, OutBuf, OutFormat, PlayOptions, Playback, SignalPath, SoftVolume, StreamFormat, Transport};
use crate::player::{OutputVolume, VolumeKind};
use crate::rate::RateRange;
use crate::usb_audio::fixed::{Dac, Fixed, Pending};
use crate::usb_audio::listing::{self, Caps, Known, Memory, UsbEntry, direct_id};
use crate::usb_audio::raised::{Keeper, Raised};
use crate::usb_audio::requests::{rate_ranges, volume_to_db};
use crate::usb_audio::dsd::report::{NativeLines, function_lines, wire_line};
use crate::usb_audio::dsd::{self as native, Answer, DacReport, DsdProfile, DsdRate, Heard, NativeSpec, Trust};
use crate::usb_audio::volume::{Scale, VolumeControl, after_listening_check, software_gain};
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

/// The Android SDK level, asked once (0 while JNI fails: asked again next time).
fn sdk() -> i32 {
    static SDK: OnceLock<i32> = OnceLock::new();
    if let Some(&v) = SDK.get() {
        return v;
    }
    match with_env(|env, _| sdk_int(env)) {
        Ok(v) => *SDK.get_or_init(|| v),
        Err(e) => {
            log::warn!("Native rate: reading the SDK level: {e:#}");
            0
        }
    }
}

/// "Maker Model" of the phone or player (Build.MANUFACTURER, Build.MODEL), for the log.
fn device_model(env: &mut JNIEnv) -> String {
    static MODEL: OnceLock<String> = OnceLock::new();
    MODEL
        .get_or_init(|| {
            let field = |env: &mut JNIEnv, name: &str| -> String {
                let Ok(v) = env.get_static_field("android/os/Build", name, "Ljava/lang/String;").and_then(|v| v.l()) else {
                    return String::new();
                };
                java_string(env, v).unwrap_or_default()
            };
            let (maker, model) = (field(env, "MANUFACTURER"), field(env, "MODEL"));
            format!("{maker} {model}").trim().to_string()
        })
        .clone()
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
    /// Full level, and nothing can move it (see [`LiveVolume::Fixed`] and [`Live::full`]).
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

/// A playback's volume went away: say so, unless another has one by now (it told its own).
fn tell_volume_gone() {
    let _levels = levels();
    let another = usb_state().has_volume();
    if !another {
        tell_volume(None);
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
    /// The native DSD stream kept running on it, if the last playback was native.
    warm: Option<NativeSession>,
}

/// A native DSD stream kept running between playbacks (the warm stream): the DAC stays locked
/// in DSD at its rate, on idle, so the next playback that needs the same stream attaches to it
/// with no restart, no lead-in and no relay click. Stopped (with its lead-out of idle) when
/// another stream is needed, the DAC goes back to Android, or it is unplugged.
struct NativeSession {
    /// What the stream runs.
    spec: NativeSpec,
    feed: Arc<NativeFeed>,
    /// The stream; taken by the playback that goes on with it. Stopped when the session drops
    /// with it still here, whatever way it goes.
    slot: Option<Arc<StreamSlot>>,
}

impl NativeSession {
    fn is_running(&self) -> bool {
        self.slot.as_ref().is_some_and(|slot| slot.stream.lock().unwrap_or_else(|p| p.into_inner()).as_ref().is_some_and(|s| s.is_running()))
    }

    fn stop(self) {
        drop(self);
    }
}

impl Drop for NativeSession {
    fn drop(&mut self) {
        let Some(slot) = self.slot.take() else { return };
        self.feed.detach();
        let stream = slot.stream.lock().unwrap_or_else(|p| p.into_inner()).take();
        slot.stopped.notify_all();
        if let Some(s) = stream {
            log_stats("native stream stopped", &s);
            // (Its lead-out of idle goes out before the stream ends.)
            drop(s);
            usb_streaming(false);
        }
    }
}

/// A playback on our driver, for telling it the DAC was unplugged, and for its volume.
struct Live {
    usb_id: i32,
    /// The output's uid, which the app's volume commands name it by.
    uid: String,
    /// The DAC, as the listener's choice of full volume knows it.
    dac: Dac,
    failure: Arc<Mutex<Option<UserError>>>,
    unplugged: Arc<AtomicBool>,
    /// This playback's volume. Taken away when the DAC stops being this playback's
    /// (unplugged, given back during a pause, the player dropped).
    volume: Option<LiveVolume>,
    /// That volume is at full level because the listener wants the DAC there (see
    /// [`set_fixed_volume_outputs`]), and nothing moves it.
    full: bool,
    /// It sends native DSD: while its layout isn't confirmed on the DAC, a listening check's
    /// cap holds (see [`UsbState::unconfirmed_native_plays`]).
    native: bool,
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
    /// Played through Android until replugged (or the app restarts): our driver failed on it.
    refused: HashSet<i32>,
    /// Access was denied, or the question left unanswered: played through Android, unasked,
    /// until replugged or access is given after all (see [`UsbState::through_android`]).
    denied: HashSet<i32>,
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
    /// The DAC report of each DAC our driver opened (or failed to) since it was plugged in.
    reports: HashMap<i32, DacReport>,
    /// The native stream each DAC last started, while nothing else has started on it since:
    /// what a listening check's answer is about.
    auditioned: HashMap<i32, DsdProfile>,
    /// While a listening check runs: its DAC model, whose own volume a stream starts at no
    /// higher than the cap, whatever level is remembered for it.
    listen_cap: Option<ListenCap>,
    /// The levels a lifted check's cap found its DAC at, for a model with none remembered,
    /// when nothing played on it to put them back on: the next stream on that control starts
    /// at them (see [`put_back_before`]). Gone with the DAC to Android, which puts its own back.
    unrestored: Vec<Unrestored>,
}

/// One of a DAC's volume controls, its scale, and levels on it, channel by channel.
type LevelsOn = (VolumeControl, Scale, Vec<i16>);

/// A DAC model, levels on one of its volume controls, and the cap of the check that left them.
type Unrestored = (String, LevelsOn, u32);

/// A listening check's hold on a DAC's own volume.
struct ListenCap {
    /// The output and USB device the check is on: only its own end lifts it, and it goes with
    /// the device.
    uid: String,
    usb_id: i32,
    name: String,
    model: String,
    /// Percent.
    cap: u32,
    /// The check's own token: only its own end lifts the cap (another check may have begun on
    /// the same output meanwhile).
    token: u64,
    /// The DAC's own levels, channel by channel, on each control the cap held down, as they
    /// stood when it first did: the check ends no louder than them (see [`put_back_before`]).
    before: Vec<LevelsOn>,
    /// A level the listener set during the check at or under the cap (one above it was held
    /// at the cap): theirs once the check ends, as it would have been without one.
    asked: Option<u32>,
    /// The check is over, but unconfirmed native DSD still played on the DAC when the app
    /// lifted the cap: it goes once that playback stops ([`UsbState::take_pending_cap`]).
    lift_pending: bool,
}

impl UsbState {
    /// A playback sends native DSD on output `uid` (DAC `usb_id`) in a layout not confirmed on
    /// that DAC: a rejected one plays noise.
    fn unconfirmed_native_plays(&self, usb_id: i32, uid: &str) -> bool {
        let confirmed = self.known.get(&usb_id).and_then(|k| k.caps.as_ref()).is_some_and(|c| c.native_trust == Some(Trust::Confirmed));
        !confirmed && self.live.iter().any(|l| l.uid == uid && l.native)
    }

    /// A listening check's cap whose lifting waited on unconfirmed native DSD, once that has
    /// stopped. (Called as a playback leaves `live`.)
    fn take_pending_cap(&mut self) -> Option<ListenCap> {
        let (usb_id, uid) = self.listen_cap.as_ref().filter(|c| c.lift_pending).map(|c| (c.usb_id, c.uid.clone()))?;
        if self.unconfirmed_native_plays(usb_id, &uid) {
            return None;
        }
        self.listen_cap.take()
    }

    /// The DAC plays through Android: our driver failed on it, or it was denied access and
    /// still has none (the user may have allowed it since, answering late).
    fn through_android(&self, usb: &UsbEntry) -> bool {
        self.refused.contains(&usb.usb_id) || (!usb.permitted && self.denied.contains(&usb.usb_id))
    }

    /// The DACs we hold or play on.
    fn ours(&self) -> HashSet<i32> {
        self.held.iter().map(|h| h.usb_id).chain(self.live.iter().map(|l| l.usb_id)).collect()
    }

    /// A playback on our driver has a volume.
    fn has_volume(&self) -> bool {
        self.live.iter().any(|l| l.volume.is_some())
    }

    /// The volume of the newest playback on our driver that has one (on output `uid`, if
    /// given), and whether it is held at full level ([`Live::full`]).
    fn volume_of(&self, uid: Option<&str>) -> Option<(LiveVolume, bool)> {
        self.live.iter().rev().filter(|l| uid.is_none_or(|u| l.uid == u)).find_map(|l| Some((l.volume.clone()?, l.full)))
    }

    /// The cap of the listening check that runs on DAC model `model`, in percent.
    fn cap_on(&self, model: &str) -> Option<u32> {
        self.listen_cap.as_ref().filter(|c| c.model == model).map(|c| c.cap)
    }

    /// The levels a listening check's cap found on this control and couldn't put back.
    fn unrestored(&self, model: &str, control: &VolumeControl) -> Option<Vec<i16>> {
        self.unrestored.iter().find(|(m, (c, ..), _)| m == model && c == control).map(|(_, (_, _, raws), _)| raws.clone())
    }

    /// The same, with that cap: taken.
    fn take_unrestored(&mut self, model: &str, control: &VolumeControl) -> Option<(Vec<i16>, u32)> {
        let i = self.unrestored.iter().position(|(m, (c, ..), _)| m == model && c == control)?;
        let (_, (_, _, raws), cap) = self.unrestored.remove(i);
        Some((raws, cap))
    }
}

static USB: LazyLock<Mutex<UsbState>> = LazyLock::new(Default::default);

/// Held while a DAC taken out of `held` is given back (its warm stream draining its lead-out,
/// its interfaces released): a DAC is opened only once that is done, so one given back by the
/// idle timer isn't found busy by a play that came meanwhile.
static RELEASING: Mutex<()> = Mutex::new(());

fn usb_state() -> std::sync::MutexGuard<'static, UsbState> {
    USB.lock().unwrap_or_else(|p| p.into_inner())
}

/// The DACs the listener wants at full volume. Locked over every change of a volume, from the
/// decision to the write and to what the media session is told of it: a level decided on before
/// a DAC was let go (or put at full level) never lands after. Taken before [`USB`], and after
/// [`RELEASING`]; nobody who holds it lists, opens or gives back a DAC.
static LEVELS: LazyLock<Mutex<Levels>> = LazyLock::new(Default::default);

type Levels = Fixed<Volume<Usbfs>>;

/// The levels a DAC held at full volume goes back to Android at, should the app be killed
/// meanwhile.
static RAISED: LazyLock<Raised> = LazyLock::new(Default::default);

/// [`RAISED`] for `usb`, one of the DACs `attached`.
fn raised_of(usb: &UsbEntry, attached: &[UsbEntry]) -> Keeper {
    RAISED.of(usb.usb_id, &usb.model_key(), &by_id(attached))
}

fn by_id(attached: &[UsbEntry]) -> Vec<(i32, String)> {
    attached.iter().map(|e| (e.usb_id, e.model_key())).collect()
}

fn levels() -> std::sync::MutexGuard<'static, Levels> {
    LEVELS.lock().unwrap_or_else(|p| p.into_inner())
}

/// Keep what our driver learns of each DAC model (its rates, its DoP rates) in `file`, so a
/// DAC plugged in again is listed with them before it is opened. The app calls this at
/// start-up; without it they are remembered only while the app runs. The levels a DAC held at full
/// volume goes back to are kept beside it.
pub fn remember_dacs_in(file: std::path::PathBuf) {
    RAISED.set_file(file.with_file_name("usb-raised.json"));
    usb_state().memory.set_file(file);
}

/// Play `usb_id` through Android from now until it is replugged.
fn refuse(usb_id: i32) {
    usb_state().refused.insert(usb_id);
}

/// Access to `usb_id` wasn't given: through Android, without asking again, while that is so.
fn deny(usb_id: i32) {
    usb_state().denied.insert(usb_id);
}

/// Try our driver again on output `uid` (every USB DAC for None) after a refusal: the next
/// playback there asks Android for access again if it has none (the user may have tapped the
/// wrong answer), instead of playing through Android until the DAC is replugged.
pub fn forget_refusal(uid: Option<&str>) {
    let ids: Vec<i32> = match uid {
        None => {
            let mut u = usb_state();
            u.refused.clear();
            u.denied.clear();
            return;
        }
        Some(uid) => list().unwrap_or_default().into_iter().filter(|d| d.uid == uid).filter_map(|d| d.usb.map(|u| u.usb_id)).collect(),
    };
    let mut u = usb_state();
    for id in ids {
        u.refused.remove(&id);
        u.denied.remove(&id);
    }
}

/// The app asked for access to USB device `usb_id` itself, with nothing playing, and didn't get
/// it: as when a playback asked, the next track plays through Android without asking once more.
/// (Nothing to note if the device is gone: its id may come back as another plug's.)
pub fn note_denied(usb_id: i32) {
    if usb_devices().iter().any(|e| e.usb_id == usb_id) {
        deny(usb_id);
    }
}

/// Give a DAC back to Android: release its interfaces and let the kernel's driver have it
/// again, then close Kotlin's connection.
fn release(usb_id: i32, dac: UsbDac<Usbfs>) {
    levels().forget(usb_id);
    drop(dac);
    usb_close(usb_id);
    log::info!("USB direct: DAC {usb_id} given back to Android");
}

/// Give back a DAC we held, stopping its warm stream first (the stream holds the DAC).
fn release_parked(h: Held) {
    let _releasing = releasing();
    give_back(h);
}

/// [`release_parked`], for a caller that holds [`RELEASING`] (from before it took `h` out of
/// `held`, so no open comes in between).
fn give_back(h: Held) {
    if let Some(w) = h.warm {
        w.stop();
    }
    release(h.usb_id, h.dac);
    usb_state().unrestored.clear();
}

/// The DAC we hold for `usb_id`, taken to play on, with its warm native stream if it has one.
/// One held for another device goes back to Android.
fn take_held(usb_id: i32) -> Option<(UsbDac<Usbfs>, Option<NativeSession>)> {
    let held = usb_state().held.take();
    match held {
        Some(h) if h.usb_id == usb_id && h.dac.is_connected() => Some((h.dac, h.warm)),
        Some(h) => {
            release_parked(h);
            None
        }
        None => None,
    }
}

/// The app is about to end, or another app is to be heard (a call): give back the DAC we still
/// hold now, rather than after [`IDLE_RELEASE`]. At the app's end the release timer would never
/// get to run, and a DAC left without its kernel driver has no sound card for any other app
/// until it is replugged (or until our next start finds it, see [`give_back_orphans`]).
pub fn give_back_now() {
    if release_held().is_some() {
        log::info!("USB direct: the DAC went back to Android at once");
    }
}

/// Give back whatever DAC we hold. Its device id, if there was one.
fn release_held() -> Option<i32> {
    let _releasing = releasing();
    let held = usb_state().held.take()?;
    let id = held.usb_id;
    give_back(held);
    Some(id)
}

fn releasing() -> std::sync::MutexGuard<'static, ()> {
    RELEASING.lock().unwrap_or_else(|p| p.into_inner())
}

/// Keep `dac` after a playback, for the next one, with its warm native stream if it has one;
/// it goes back to Android after [`IDLE_RELEASE`] if nothing picks it up.
fn park(usb_id: i32, dac: UsbDac<Usbfs>, warm: Option<NativeSession>) {
    if !dac.is_connected() {
        release_parked(Held { usb_id, dac, parked: 0, warm });
        return;
    }
    let (parked, old) = {
        let mut u = usb_state();
        u.parkings += 1;
        let parked = u.parkings;
        (parked, u.held.replace(Held { usb_id, dac, parked, warm }))
    };
    if let Some(old) = old {
        release_parked(old);
    }
    let timer = std::thread::Builder::new().name("usb-release".into()).spawn(move || {
        std::thread::sleep(IDLE_RELEASE);
        let _releasing = releasing();
        let held = {
            let mut u = usb_state();
            if u.held.as_ref().is_some_and(|h| h.parked == parked) { u.held.take() } else { None }
        };
        if let Some(h) = held {
            log::info!("USB direct: nothing played for {} s", IDLE_RELEASE.as_secs());
            give_back(h);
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
        u.denied.remove(&usb_id);
        if attached {
            (None, false)
        } else {
            u.known.remove(&usb_id);
            u.orphan_checked.remove(&usb_id);
            u.unpaired_since.remove(&usb_id);
            u.reports.remove(&usb_id);
            u.auditioned.remove(&usb_id);
            if u.listen_cap.as_ref().is_some_and(|c| c.usb_id == usb_id) {
                u.listen_cap = None;
            }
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
    if !attached {
        RAISED.detached(usb_id);
        levels().forget(usb_id);
    }
    if volume_gone {
        tell_volume_gone();
    }
    if let Some(h) = held {
        release_parked(h);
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
    /// DSD rates our driver found the DAC can carry natively, and how sure we are of it.
    direct_native: Vec<u32>,
    native_trust: Option<Trust>,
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
/// asking (never a permission dialog for this) and don't hold or play on. One that was held at
/// full volume goes back at the level it had before that. Returns the ids of
/// those given back. Failures are only logged.
fn give_back_orphans(usb: &[UsbEntry]) -> HashSet<i32> {
    let _one = ORPHAN_CHECK.lock().unwrap_or_else(|p| p.into_inner());
    RAISED.attached(&by_id(usb));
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
        let r = usb_open(e.usb_id).and_then(|(fd, _)| {
            crate::usb_audio::stream::give_back_orphan_fd(fd, raised_of(e, usb)).map_err(anyhow::Error::from)
        });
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

/// An AudioFormat.ENCODING_* value as the log says it.
fn encoding_name(e: i32) -> String {
    match e {
        1 => "DEFAULT".into(),
        ENCODING_PCM_16BIT => "PCM_16BIT".into(),
        3 => "PCM_8BIT".into(),
        ENCODING_PCM_FLOAT => "PCM_FLOAT".into(),
        5 => "AC3".into(),
        6 => "E_AC3".into(),
        7 => "DTS".into(),
        8 => "DTS_HD".into(),
        13 => "IEC61937".into(),
        14 => "DOLBY_TRUEHD".into(),
        ENCODING_PCM_24BIT_PACKED => "PCM_24BIT_PACKED".into(),
        ENCODING_PCM_32BIT => "PCM_32BIT".into(),
        n => format!("encoding {n}"),
    }
}

/// One output device as the output log describes it: what Android says it can take (an empty
/// list means "anything").
fn describe_device(env: &mut JNIEnv, d: &JObject, id: i32, kind: i32, listed: bool) -> jni::errors::Result<String> {
    env.with_local_frame(8, |env| {
        let name_obj = env.call_method(d, "getProductName", "()Ljava/lang/CharSequence;", &[])?.l()?;
        let name = java_string(env, name_obj)?;
        let rates_obj = env.call_method(d, "getSampleRates", "()[I", &[])?.l()?;
        let rates = int_array(env, rates_obj)?;
        let enc_obj = env.call_method(d, "getEncodings", "()[I", &[])?.l()?;
        let encodings = int_array(env, enc_obj)?;
        let counts_obj = env.call_method(d, "getChannelCounts", "()[I", &[])?.l()?;
        let counts = int_array(env, counts_obj)?;
        let list = |v: &[i32]| if v.is_empty() { "any".to_string() } else { v.iter().map(i32::to_string).collect::<Vec<_>>().join(" ") };
        let encodings = if encodings.is_empty() {
            "any".to_string()
        } else {
            encodings.iter().map(|&e| encoding_name(e)).collect::<Vec<_>>().join(" ")
        };
        Ok(format!(
            "Android output: id {id}, type {kind}{}, \"{}\", rates {}, encodings {encodings}, channels {}",
            if listed { "" } else { " (not listed)" },
            name.trim(),
            list(&rates),
            list(&counts),
        ))
    })
}

/// Write Android's outputs to the log, when they changed since the last time: the picker
/// lists them every few seconds.
fn log_outputs(env: &mut JNIEnv, mixer: u32, lines: &[String]) {
    static LAST: Mutex<String> = Mutex::new(String::new());
    let sdk = sdk_int(env).unwrap_or(0);
    let mut text = format!(
        "Android outputs: {}, {} (SDK {sdk}), mixer {mixer} Hz",
        device_model(env),
        native_rate::android_version(sdk)
    );
    for l in lines {
        text.push('\n');
        text.push_str(l);
    }
    let mut last = LAST.lock().unwrap_or_else(|p| p.into_inner());
    if *last != text {
        for l in text.lines() {
            log::info!("{l}");
        }
        *last = text;
    }
}

/// Android's outputs, and its mixer's rate.
fn android_outputs() -> Result<(Vec<Raw>, u32)> {
    with_env(|env, ctx| {
        let am = audio_manager(env, ctx)?;
        let mixer = mixer_rate(env, &am)?;
        let mut out = Vec::new();
        let mut described = Vec::new();
        for d in device_objects(env, &am)? {
            let id = env.call_method(&d, "getId", "()I", &[])?.i()?;
            let kind = env.call_method(&d, "getType", "()I", &[])?.i()?;
            let classified = classify(kind);
            match describe_device(env, &d, id, kind, classified.is_some()) {
                Ok(line) => described.push(line),
                Err(e) => {
                    // (Only the log's line is lost: the listing goes on.)
                    let _ = env.exception_clear();
                    described.push(format!("Android output: id {id}, type {kind}: {e}"));
                }
            }
            let Some((transport, builtin, prio)) = classified else { continue };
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
        log_outputs(env, mixer, &described);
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
            let refused = u.through_android(e);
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
            direct_dop: caps.as_ref().map(|c| c.dop.clone()).unwrap_or_default(),
            direct_native: caps.as_ref().map(|c| c.native.clone()).unwrap_or_default(),
            native_trust: caps.and_then(|c| c.native_trust),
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

    /// Native DSD at `dsd_rate` through our driver (as far as it knows the DAC yet).
    pub fn carries_native(&self, dsd_rate: u32) -> bool {
        self.info().is_ok_and(|i| i.direct_native.contains(&dsd_rate))
    }
}

impl DeviceInfo {
    /// What our driver offers of native DSD on this output, as of when it was listed: how sure
    /// we are, and the DSD rates it carries. None where it offers none (not a DAC on our
    /// driver, not opened yet, or no layout we can send safely).
    pub fn native_dsd(&self) -> Option<(Trust, Vec<u32>)> {
        self.native_trust.filter(|&t| t != Trust::NotOffered && !self.direct_native.is_empty()).map(|t| (t, self.direct_native.clone()))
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
    /// A native-rate stream on one of Android's own outputs (see [`crate::native_rate`]).
    Native(aaudio::Stream),
    /// Our own driver.
    Usb(UsbOut),
}

/// A stream on a DAC we drive ourselves.
struct UsbOut {
    usb_id: i32,
    dac: Option<UsbDac<Usbfs>>,
    stream: Arc<StreamSlot>,
    /// A native DSD stream: what it runs, and the feed this playback is attached to.
    native: Option<Box<(NativeSpec, Arc<NativeFeed>)>>,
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
        // A native stream goes on, on idle, with the DAC (the warm stream). This playback is
        // detached from it first: nothing reads it after this.
        if let Some((spec, feed)) = self.native.take().map(|b| *b) {
            feed.detach();
            let slot = std::mem::replace(&mut self.stream, StreamSlot::empty());
            let warm = NativeSession { spec, feed, slot: Some(slot) };
            match self.dac.take() {
                Some(dac) if warm.is_running() => park(self.usb_id, dac, Some(warm)),
                Some(dac) => {
                    warm.stop();
                    park(self.usb_id, dac, None);
                }
                None => warm.stop(),
            }
            return;
        }
        let stream = self.stream.stream.lock().unwrap_or_else(|p| p.into_inner()).take();
        self.stream.stopped.notify_all();
        if let Some(s) = stream {
            log_stats("stream stopped", &s);
            drop(s);
            usb_streaming(false);
        }
        if let Some(dac) = self.dac.take() {
            park(self.usb_id, dac, None);
        }
    }
}

impl StreamSlot {
    fn new(stream: UsbStream) -> Arc<Self> {
        Arc::new(Self { stream: Mutex::new(Some(stream)), stopped: Condvar::new() })
    }

    fn empty() -> Arc<Self> {
        Arc::new(Self { stream: Mutex::new(None), stopped: Condvar::new() })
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
    // (A DAC being given back holds its interfaces until it is.)
    drop(releasing());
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
            let mut report = report_of(usb, name, &raw);
            report.setup_failed = Some(e.to_string());
            keep_report(usb_id, report);
            usb_close(usb_id);
            return Err(match e {
                UsbAudioError::DeviceGone => Direct::Tell(UserError::DeviceUnplugged.into()),
                UsbAudioError::Busy { .. } => Direct::Tell(UserError::DeviceBusy.into()),
                e => Direct::Fallback { why: format!("our driver can't take {name}: {e}"), claimed: true },
            });
        }
    };
    dac.keep_levels(raised_of(usb, &usb_devices()));
    // The report from here on has what the descriptors say, also if what follows fails.
    let mut report = report_of(usb, name, &raw);
    report.bcd = Some(dac.device().bcd_device);
    report.speed = Some(dac.speed());
    report.uac = Some(format!("{:?}", dac.function().uac));
    (report.alts, report.clocks) = function_lines(dac.function());
    let ranges = match dac.rates() {
        Ok(r) => r,
        Err(e) => {
            report.setup_failed = Some(format!("asking for its rates: {e}"));
            keep_report(usb_id, report);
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
    let model = usb.model_key();
    report.pcm_rates = Some(if rates.is_empty() { "none".to_string() } else { output::format_rates(&rates) });
    report.dop = dop.iter().filter_map(|&r| DsdRate::from_hz(r)).collect();
    if rates.is_empty() {
        report.setup_failed = Some("no stereo PCM rate our driver can play".into());
        keep_report(usb_id, report);
        release(usb_id, dac);
        return Err(Direct::Fallback { why: format!("{name} lists no stereo PCM rate our driver can play"), claimed: true });
    }
    let mut caps = Caps::new(&rates, &dop);
    // Native DSD: what the DAC's profile gives, at the rates its raw alt's clock runs, but
    // those it turned down before. Only asked of the DAC (GET RANGE on that clock), never set.
    let memory = usb_state().memory.dsd(&model);
    let r = resolution(&dac, &memory);
    if let Some(p) = r.profile {
        match dac.raw_caps(&p) {
            Ok(raw) => {
                // (Not above what the DSD file readers open: no file could be played at it.)
                caps.native = raw
                    .rates
                    .iter()
                    .map(|d| d.hz())
                    .filter(|hz| !memory.refused.contains(hz) && *hz <= crate::dsd::MAX_DSD_RATE)
                    .collect();
                report.raw = vec![raw];
            }
            Err(e) => log::warn!("USB direct: {name}: asking the native DSD clock for its rates: {e}"),
        }
    }
    caps.native_trust = (!caps.native.is_empty()).then_some(r.trust);
    report.native = Some(NativeLines::new(&r, memory.heard));
    report.refused = memory.refused.iter().filter_map(|&hz| DsdRate::from_hz(hz)).collect();
    // "Confirmed" alone when the reason says the same; the 48 kHz family by name, as in the report.
    let (trust, why) = (format!("{:?}", r.trust), format!("{:?}", r.why));
    log::info!(
        "USB direct: {name}: native DSD {trust}{}{}",
        if why == trust { String::new() } else { format!(" ({why})") },
        if caps.native.is_empty() { String::new() } else { format!(", {}", caps.native.iter().map(|&hz| DsdRate::from_hz(hz).map_or_else(|| crate::dsd::dsd_name(hz), |d| d.to_string())).collect::<Vec<_>>().join(", ")) },
    );
    let mut u = usb_state();
    let known = u.known.entry(usb_id).or_default();
    known.caps = Some(caps.clone());
    known.native_profile = r.profile;
    u.memory.learn(&model, caps);
    drop(u);
    keep_report(usb_id, report);
    Ok(dac)
}

/// Keep `report` as the DAC's, with the last stream the one before it had (it is about this
/// plug-in, not this opening).
fn keep_report(usb_id: i32, mut report: DacReport) {
    let mut u = usb_state();
    if report.last_stream.is_none() {
        report.last_stream = u.reports.get(&usb_id).and_then(|r| r.last_stream.clone());
    }
    u.reports.insert(usb_id, report);
}

/// What native DSD the DAC gets: our table's row for it, else the heuristic, with what the
/// listener told us of it.
fn resolution(dac: &UsbDac<Usbfs>, memory: &listing::DsdMemory) -> native::Resolution {
    let d = dac.device();
    native::resolve(d.vendor_id, d.product_id, d.bcd_device, &dac.function().streams, memory.layout_override, memory.heard)
}

/// The start of a DAC's report: what UsbManager and the descriptors say, before our driver
/// asks the DAC anything.
fn report_of(usb: &UsbEntry, name: &str, raw: &[u8]) -> DacReport {
    DacReport {
        name: name.to_string(),
        vid: usb.vendor,
        pid: usb.product,
        version: usb.version.clone(),
        maker: usb.maker.clone(),
        product: usb.name.clone(),
        model_key: usb.model_key(),
        descriptors: raw.to_vec(),
        ..Default::default()
    }
}

/// Play on `usb` with our own driver.
fn start_direct(device: &Device, info: &DeviceInfo, usb: &UsbEntry, track: &Arc<Track>, opts: &PlayOptions) -> Result<Player, Direct> {
    let name = info.name.trim().to_string();
    let usb_id = usb.usb_id;
    let (dac, warm) = match take_held(usb_id) {
        Some(held) => held,
        None => {
            if !usb.permitted {
                log::info!("USB direct: asking for access to {name}");
                match usb_request_permission(usb_id, PERMISSION_WAIT) {
                    Some(true) => log::info!("USB direct: access to {name} allowed"),
                    Some(false) => {
                        deny(usb_id);
                        return Err(Direct::Fallback { why: format!("access to {name} denied"), claimed: false });
                    }
                    None => {
                        deny(usb_id);
                        return Err(Direct::Fallback { why: format!("no answer to the access request for {name}"), claimed: false });
                    }
                }
            }
            match open_dac(usb, &name) {
                Ok(dac) => (dac, None),
                Err(e) => {
                    if matches!(e, Direct::Fallback { .. }) {
                        refuse(usb_id);
                    }
                    return Err(e);
                }
            }
        }
    };
    match play_direct(device, &name, usb, &info.uid, &dac, warm, track, opts) {
        Ok(mut p) => {
            if let Out::Usb(u) = &mut p.out {
                u.dac = Some(dac);
            }
            Ok(p)
        }
        Err(Direct::Tell(e)) => {
            // The DAC can't play this, but stays ours for what comes next.
            park(usb_id, dac, None);
            Err(Direct::Tell(e))
        }
        Err(Direct::Fallback { why, .. }) => {
            refuse(usb_id);
            release(usb_id, dac);
            Err(Direct::Fallback { why, claimed: true })
        }
    }
}

/// Plan the playback for what the DAC plays and start a stream on it, or go on with `warm`
/// (the native stream kept running since the last playback) where it runs what this one needs.
/// The returned player has no DAC yet: the caller puts it in.
#[allow(clippy::too_many_arguments)]
fn play_direct(
    device: &Device,
    name: &str,
    usb: &UsbEntry,
    uid: &str,
    dac: &UsbDac<Usbfs>,
    warm: Option<NativeSession>,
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
    let wire_dsd = output::wire_dsd_rate(track, opts);
    // Native where the listener chose it for this DAC and its raw alt carries the rate. In
    // Native a rate it doesn't carry goes to PCM, never to DoP.
    let native = if opts.native_dsd { wire_dsd.and_then(|hz| native_spec(dac, usb, name, hz)) } else { None };
    // A layout not confirmed on this DAC plays only inside its listening check (the check's
    // volume cap set for this model): a saved Native choice from before a firmware or table
    // change doesn't send it unheard. Elsewhere it goes to PCM.
    // (The check's token: the hold below is let go only while that same check still runs.)
    let audition = usb_state().listen_cap.as_ref().filter(|c| c.model == usb.model_key()).map(|c| c.token);
    let native = native.filter(|&(_, trust)| {
        let ok = trust == Trust::Confirmed || audition.is_some();
        if !ok {
            log::info!("USB direct: {name}: native DSD isn't confirmed on this DAC and no listening check runs: PCM");
        }
        ok
    });
    let dop_ok = !opts.native_dsd && wire_dsd.is_some_and(|r| dac.supports_dop(r).unwrap_or(false));
    let opts_eff = PlayOptions { exclusive: true, ..opts.clone() };
    let speakers = crate::channels::default_layout(2);
    // The plan sees a native wire as a DoP wire at its payload rate (DSD/16): the same frames,
    // written into the native layout at the end instead of into DoP words.
    let planned = native.and_then(|(spec, _)| {
        let mut with = rates.clone();
        with.push(RateRange::exact(f64::from(spec.dsd.hz() / 16)));
        output::plan(track, &opts_eff, &with, name, true, &speakers).ok().filter(|p| p.dop)
    });
    let native = native.filter(|_| planned.is_some());
    // A DSD file opened for the native wire (as its payload), or PCM to be encoded for it, that
    // it can't carry now (this connection's bandwidth, the raw clock no longer offers the rate,
    // or the layout isn't confirmed and no check runs): the app plays it again as PCM. Planned
    // without DoP, a DSD file would only fail as DoP refused, and PCM would lose its encoder
    // without a word.
    if opts.native_dsd && native.is_none() && wire_dsd.is_some() {
        let dsd = wire_dsd.map_or_else(|| "DSD".to_string(), crate::dsd::dsd_name);
        log::info!("USB direct: {name} can't carry {dsd} natively now: PCM");
        return Err(Direct::Tell(UserError::NativeRefused { device: name.trim().to_string(), dsd, remembered: false }.into()));
    }
    let plan = match planned {
        Some(p) => p,
        None => output::plan(track, &opts_eff, &rates, name, dop_ok, &speakers).map_err(tell)?,
    };
    if let Some(out) = opts.dsp.dsd_out.filter(|_| plan.encode.is_none() && !track.is_dop()) {
        log::info!(
            "USB direct: {} asked for, PCM planned ({} Hz source, {} at {} Hz {})",
            crate::dsd::dsd_name(out.rate.hz()),
            track.sample_rate,
            if opts.native_dsd { "native" } else { "DoP" },
            out.rate.wire_rate(),
            if dop_ok { "possible" } else { "not possible" },
        );
    }
    // The warm stream goes on only for this same native stream. Anything else needs the DAC's
    // interfaces: it stops first, with its lead-out.
    let warm = match warm {
        Some(w) if native.is_some_and(|(spec, _)| spec == w.spec) && w.is_running() => Some(w),
        Some(w) => {
            w.stop();
            None
        }
        None => None,
    };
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
    // (A native stream has no sample format: the feed writes its bytes.)
    let format = match native {
        Some(_) => OutFormat::I32 { bits: 32 },
        None => dac.out_format(want).map_err(refusal)?,
    };

    let channels = 2usize;
    let playback = Playback::new(track.clone(), &opts_eff, &plan, rate as f64).map_err(tell)?;
    // The player's own volume as the listener left it for this DAC model, in place before the
    // first sample goes out: never a moment louder than that. (Only a DAC found without a
    // volume of its own was ever given one; any other starts at full level, untouched.)
    // (Not where the listener wants the DAC at full volume: nothing is scaled there.)
    let at = Dac { usb_id, name: name.trim().to_string(), model: usb.model_key() };
    let software = usb_state().memory.software_volume(&at.model).map(|p| p.min(100));
    // Held until the stream is among `live`: a choice of full volume made (or taken back) while
    // it starts waits, and finds it, so nothing plays on at a level given up meanwhile.
    let mut lv = levels();
    let stream_alt = match native {
        Some((spec, _)) => (spec.profile.interface, spec.profile.alt_setting),
        None => dac.alt_for(want).map_err(refusal)?,
    };
    let full = full_before_start(&mut lv, dac, stream_alt, &at);
    if let Some(p) = software.filter(|_| !full) {
        playback.start_at_volume(software_gain(p));
    }
    let io = Box::new(IoContext { playback, format, channels });
    let io_addr = &*io as *const IoContext as usize;
    // A listening check's stream sends DSD idle until the DAC's own volume is down to the
    // check's cap: none of the layout being heard goes out before it.
    let hold = native.is_some() && audition.is_some();
    if hold {
        io.playback.set_paused(true);
    }
    let failure = Arc::new(Mutex::new(None));
    let fail = {
        let failure = failure.clone();
        move |e: UsbAudioError| {
            *failure.lock().unwrap() = Some(stream_failure(e));
            // SAFETY: as for the render callback (this runs on the streaming thread, while the
            // playback is attached).
            unsafe { &*(io_addr as *const IoContext) }.playback.set_paused(true);
        }
    };
    let (slot, native_out) = match native {
        Some((spec, _)) => {
            // The warm stream goes on if it still runs once this playback is attached to it
            // (from then on its errors are this playback's). One that ended meanwhile stops
            // here, and a new stream starts.
            let mut reused = None;
            if let Some(mut w) = warm {
                // SAFETY: `io` is boxed and outlives the attachment: the player's UsbOut
                // detaches it (stop) before `io` drops; a session dropped here detaches it.
                unsafe { w.feed.attach(io.playback.shared(), Box::new(fail.clone())) };
                if w.is_running() {
                    reused = w.slot.take().map(|slot| (w.feed.clone(), slot));
                } else {
                    // It ended between the two looks: its error may have reached this playback
                    // already. Once it is stopped (detached: nothing more comes from it), this
                    // playback starts afresh on a new stream.
                    drop(w);
                    *failure.lock().unwrap() = None;
                    io.playback.set_paused(opts.start_paused || hold);
                }
            }
            let feed = reused.as_ref().map_or_else(NativeFeed::new, |(f, _)| f.clone());
            if reused.is_none() {
                // SAFETY: as above.
                unsafe { feed.attach(io.playback.shared(), Box::new(fail)) };
            }
            let slot = match reused.map(|(_, slot)| slot) {
                Some(slot) => {
                    log::info!("USB direct: {name}: the native {} stream goes on: no restart", spec.dsd);
                    slot
                }
                None => match dac.start_native(spec, feed.render(spec.profile.layout, channels), feed.on_error()) {
                    Ok(stream) => {
                        let slot = StreamSlot::new(stream);
                        watch_stats(slot.clone());
                        // (Matched when the stream stops: UsbOut::stop, or the warm stream's end.)
                        usb_streaming(true);
                        slot
                    }
                    Err(e) => {
                        feed.detach();
                        return Err(native_refusal(e, name, usb, spec));
                    }
                },
            };
            (slot, Some(Box::new((spec, feed))))
        }
        None => {
            let render: Render = Box::new(move |data: &mut [u8], _frames: usize, fill: Fill| {
                // SAFETY: `io` is boxed and outlives the stream: the player stops the stream
                // (joining its thread) before `io` drops. `data` holds whole frames in `format`.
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
            let on_error: OnError = Box::new(fail);
            let stream = dac.start(want, render, on_error).map_err(refusal)?;
            if stream.out_format() != Some(format) {
                drop(stream);
                return Err(Direct::Fallback { why: format!("{name}: the stream took another sample format than planned"), claimed: true });
            }
            let slot = StreamSlot::new(stream);
            watch_stats(slot.clone());
            // (Matched by the one in UsbOut::stop, which the player's drop always runs.)
            usb_streaming(true);
            (slot, None)
        }
    };
    let Some(si) = slot.stream.lock().unwrap_or_else(|p| p.into_inner()).as_ref().map(|s| s.info().clone()) else {
        return Err(Direct::Tell(UserError::DeviceStalled.into()));
    };
    let wire = native.map(|(spec, _)| format!(", native {} as {}", spec.dsd, wire_line(spec.profile.layout, spec.dsd)));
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
        wire.as_deref().unwrap_or(if plan.dop { ", DoP" } else { "" }),
    );
    let mut u = usb_state();
    match native {
        Some((spec, _)) => u.auditioned.insert(usb_id, spec.profile),
        None => u.auditioned.remove(&usb_id),
    };
    if let Some(r) = u.reports.get_mut(&usb_id) {
        r.last_stream = Some(format!(
            "{} Hz, alt {} of interface {}, {} bits in {} bytes, {:?} feedback, {} frames of lead-in{}",
            si.rate,
            si.alt_setting,
            si.interface,
            si.bit_resolution,
            si.subslot_bytes,
            si.feedback,
            si.lead_in_frames,
            wire.as_deref().unwrap_or(if plan.dop { ", DoP" } else { ", PCM" }),
        ));
    }
    drop(u);
    // What goes over the wire: for a native stream its own frames, of its subslot's width.
    let physical = StreamFormat {
        sample_rate: native.map_or(rate as f64, |(spec, _)| f64::from(spec.frame_rate())),
        bits: native.map_or(u32::from(si.bit_resolution), |(spec, _)| 8 * spec.profile.layout.subslot_bytes() as u32),
        float: false,
        channels: channels as u32,
        non_mixable: true,
    };
    let mut path = output::signal_path(track, &opts_eff, &plan, rate as f64, Some(physical), format, true, Transport::Usb);
    path.usb_driver = true;
    if let Some((spec, trust)) = native {
        let confirmed = trust == Trust::Confirmed;
        path.native = Some(NativeWire { layout: spec.profile.layout, dsd: spec.dsd, confirmed, perfect: path.bit_perfect });
        // Bit-perfect is said only where the layout was confirmed on this DAC.
        path.bit_perfect &= confirmed;
    }
    // Live before the hold is let go: from here a listening check that ends finds this native
    // stream playing, and its cap holds until the stream stops (see `set_listening_cap`).
    let unplugged = Arc::new(AtomicBool::new(false));
    let (volume, full, shown) = live_volume(&mut lv, dac, &si, &at, &io.playback, software);
    usb_state().live.push(Live {
        usb_id,
        uid: uid.to_string(),
        dac: at,
        failure: failure.clone(),
        unplugged: unplugged.clone(),
        volume: Some(volume.clone()),
        full,
        native: native.is_some(),
    });
    tell_volume(Some(shown));
    drop(lv);
    if hold && failure.lock().unwrap().is_none() {
        // Released only with every channel of the DAC's own volume read back under the cap. A
        // DAC with none (DSD can't be scaled) has the listener's own volume and the warning; one
        // that can't be read back or set stays on idle, paused, for the listener to decide.
        // Only while the check this stream was started for still runs on this DAC: one ended
        // (or begun again) meanwhile took its cap along, and nothing unconfirmed goes out.
        // (A check called off with this stream already live leaves its cap pending a lift.)
        let running = |c: &&ListenCap| Some(c.token) == audition && c.usb_id == usb_id && !c.lift_pending;
        let cap = usb_state().listen_cap.as_ref().filter(running).map(|c| c.cap);
        let safe = match (&volume, cap) {
            (_, None) => false,
            (LiveVolume::Dac { handle, .. }, Some(c)) => {
                handle.raws().is_ok_and(|raws| raws.iter().all(|&r| r <= handle.scale().raw(c)))
            }
            // None that the DSD path can move: safe only if the DAC has none on it at all. One
            // its descriptors give that didn't answer may stand at any level.
            _ => !dac.advertises_volume(si.interface, si.alt_setting),
        };
        // Checked again as the hold goes, with the state locked: a check called off meanwhile
        // finds this stream either still held (and refused below) or already playing under the
        // cap it then keeps.
        let u = usb_state();
        let safe = safe && u.listen_cap.as_ref().filter(running).is_some();
        if safe {
            io.playback.set_paused(opts.start_paused);
        }
        drop(u);
        if !safe {
            // Not a pause the listener could press Play on: no native stream at all, and the
            // app plays the track as PCM. (Stopped the usual way: as a player, dropped, which
            // takes it out of `live` too.)
            log::warn!("USB direct: {name}: its own volume isn't confirmed under the listening check's level: no native DSD");
            let dsd = native.map_or_else(|| "DSD".to_string(), |(spec, _)| spec.dsd.to_string());
            drop(Player {
                device: device.clone(),
                out: Out::Usb(UsbOut { usb_id, dac: None, stream: slot, native: native_out }),
                io,
                failure,
                unplugged,
                released: false,
                path,
            });
            return Err(Direct::Tell(UserError::NativeRefused { device: name.trim().to_string(), dsd, remembered: false }.into()));
        }
    }
    Ok(Player {
        device: device.clone(),
        out: Out::Usb(UsbOut { usb_id, dac: None, stream: slot, native: native_out }),
        io,
        failure,
        unplugged,
        released: false,
        path,
    })
}

/// The native stream for DSD at `dsd_hz` on this DAC, with how sure we are of it: None where
/// its profile offers none, its raw alt's clock doesn't run the rate, or it turned the rate
/// down before.
fn native_spec(dac: &UsbDac<Usbfs>, usb: &UsbEntry, name: &str, dsd_hz: u32) -> Option<(NativeSpec, Trust)> {
    let dsd = DsdRate::from_hz(dsd_hz)?;
    let memory = usb_state().memory.dsd(&usb.model_key());
    let r = resolution(dac, &memory);
    let found = r.profile.filter(|_| !memory.refused.contains(&dsd_hz)).and_then(|profile| match dac.raw_caps(&profile) {
        Ok(raw) => raw.rates.contains(&dsd).then_some(NativeSpec { dsd, profile }),
        Err(e) => {
            log::warn!("USB direct: {name}: asking the native DSD clock for its rates: {e}");
            None
        }
    });
    if found.is_none() {
        log::info!("USB direct: {name} doesn't carry {dsd} natively ({:?}, {:?}): PCM", r.trust, r.why);
    }
    found.map(|spec| (spec, r.trust))
}

/// A native stream that didn't start, as the listener is told it (the app then plays the file
/// as PCM). A rate the DAC set to something else is remembered for the model, so it plays as
/// PCM from then on; one it couldn't run just now (an external clock not locked, a clock that
/// didn't settle) is tried again next time.
fn native_refusal(e: UsbAudioError, name: &str, usb: &UsbEntry, spec: NativeSpec) -> Direct {
    use UsbAudioError::*;
    let refused = |remembered: bool| {
        Direct::Tell(UserError::NativeRefused { device: name.trim().to_string(), dsd: spec.dsd.to_string(), remembered }.into())
    };
    match e {
        RateUnsupported { .. } | RateNotAccepted { got: None, .. } | NoNativeAlt { .. } => {
            log::warn!("USB direct: {name} can't run native {} now: {e}; PCM this time", spec.dsd);
            refused(false)
        }
        RateNotAccepted { got: Some(_), .. } => {
            let hz = spec.dsd.hz();
            let model = usb.model_key();
            log::warn!("USB direct: {name} turned down native {}: {e}; PCM from now on", spec.dsd);
            let mut u = usb_state();
            u.memory.refuse_native(&model, hz);
            let caps = u.known.get_mut(&usb.usb_id).and_then(|k| k.caps.as_mut()).map(|c| {
                c.native.retain(|&r| r != hz);
                if c.native.is_empty() {
                    c.native_trust = None;
                }
                c.clone()
            });
            if let Some(c) = caps {
                u.memory.learn(&model, c);
            }
            if let Some(r) = u.reports.get_mut(&usb.usb_id)
                && !r.refused.contains(&spec.dsd)
            {
                r.refused.push(spec.dsd);
            }
            refused(true)
        }
        // Never a fall back to Android for this: the DAC stays ours, the listener is told.
        DeviceGone => Direct::Tell(UserError::DeviceUnplugged.into()),
        // Anything else (the raw alt not taken: no bandwidth for it, a transfer that failed):
        // not this time, and PCM may well work. A PCM start that fails too says why itself.
        e => {
            log::warn!("USB direct: {name} didn't start native {}: {e}; PCM this time", spec.dsd);
            refused(false)
        }
    }
}

/// The DAC report of output `uid` as text, if our driver has opened that DAC (or tried to)
/// since it was plugged in. `app`: the app's version; `mode`: the DSD mode the listener chose
/// for it ("PCM", "DoP" or "Native").
pub fn dac_report(uid: &str, app: &str, mode: Option<&str>) -> Option<String> {
    let usb_id = list().ok()?.into_iter().find(|d| d.uid == uid)?.usb?.usb_id;
    let mut r = usb_state().reports.get(&usb_id)?.clone();
    r.app = format!("{app}, {}", android_build());
    r.mode = mode.map(str::to_string);
    Some(r.text())
}

/// "Android 15 (SDK 35), Google Pixel 9" for the report.
fn android_build() -> String {
    let r = with_env(|env, _| {
        let field = |env: &mut JNIEnv, class: &str, name: &str| -> jni::errors::Result<String> {
            let o = env.get_static_field(class, name, "Ljava/lang/String;")?.l()?;
            java_string(env, o)
        };
        let release = field(env, "android/os/Build$VERSION", "RELEASE")?;
        let sdk = sdk_int(env)?;
        let maker = field(env, "android/os/Build", "MANUFACTURER")?;
        let model = field(env, "android/os/Build", "MODEL")?;
        Ok(format!("Android {release} (SDK {sdk}), {maker} {model}"))
    });
    r.unwrap_or_else(|e| format!("Android (unknown: {e:#})"))
}

/// The listener's answer to the one-time listening check of native DSD on output `uid`: kept
/// for the DAC model, for the layout and alt setting of the native stream it last started.
/// Clean makes it Confirmed; anything else takes native DSD away from it. False if `uid` isn't
/// a DAC whose last stream was native (none started, or PCM or DoP played since): the answer
/// would be about something the listener didn't hear.
pub fn set_native_heard(uid: &str, answer: Answer) -> bool {
    let Some(usb) = list().ok().and_then(|l| l.into_iter().find(|d| d.uid == uid)).and_then(|d| d.usb) else { return false };
    let model = usb.model_key();
    let mut u = usb_state();
    let Some(p) = u.auditioned.get(&usb.usb_id).copied() else { return false };
    let memory = u.memory.dsd(&model);
    let heard = Heard { answer, layout: p.layout, interface: p.interface, alt_setting: p.alt_setting };
    u.memory.set_heard(&model, heard);
    let caps = u.known.get_mut(&usb.usb_id).and_then(|k| k.caps.as_mut()).map(|c| {
        if answer == Answer::Clean {
            c.native_trust = (!c.native.is_empty()).then_some(Trust::Confirmed);
        } else {
            c.native.clear();
            c.native_trust = None;
        }
        c.clone()
    });
    if let Some(c) = caps {
        u.memory.learn(&model, c);
    }
    if let Some(n) = u.reports.get_mut(&usb.usb_id).and_then(|r| r.native.as_mut()) {
        n.hear(heard);
    }
    log::info!("USB direct: listening check of native DSD on {}: {answer:?} (was {:?})", usb.name.trim(), memory.heard.map(|h| h.answer));
    true
}

/// While the one-time listening check runs on output `uid` (`Some(percent)`), a stream on that
/// DAC model starts with its own volume no higher than that; None ends it. False if `uid` isn't
/// a DAC on our driver.
pub fn set_listening_cap(uid: &str, cap: Option<u32>, token: u64) -> bool {
    let Some(cap) = cap else {
        // Lifting it needs no device (the DAC may be gone), and lifts only this check's own.
        let lifted = {
            let mut u = usb_state();
            let Some(usb_id) = u.listen_cap.as_ref().filter(|c| c.uid == uid && c.token == token).map(|c| c.usb_id) else {
                return true;
            };
            // Native DSD the listener hasn't confirmed still plays on it (the app's word that it
            // stopped can come before it has): the cap holds until it does.
            if u.unconfirmed_native_plays(usb_id, uid) {
                log::info!("USB direct: the listening check is over, but unconfirmed native DSD still plays: its volume cap holds until that stops");
                if let Some(c) = u.listen_cap.as_mut() {
                    c.lift_pending = true;
                }
                return false;
            }
            u.listen_cap.take()
        };
        put_back_before(lifted);
        return true;
    };
    let Some(info) = list().ok().and_then(|l| l.into_iter().find(|d| d.uid == uid)) else { return false };
    let name = info.name.trim().to_string();
    let Some(usb) = info.usb else { return false };
    let mut u = usb_state();
    // (A check begun again on the same output while the last one's cap still holds: the DAC
    // still stands at that cap, and the level before it is the one to put back.)
    let model = usb.model_key();
    let (mut before, asked) = u.listen_cap.take().filter(|c| c.uid == uid).map_or_else(|| (Vec::new(), None), |c| (c.before, c.asked));
    if before.is_empty() {
        let (mine, rest): (Vec<_>, Vec<_>) = std::mem::take(&mut u.unrestored).into_iter().partition(|(m, ..)| *m == model);
        u.unrestored = rest;
        before = mine.into_iter().map(|(_, levels, _)| levels).collect();
    }
    u.listen_cap = Some(ListenCap { uid: uid.to_string(), usb_id: usb.usb_id, name, model, cap: cap.min(100), token, before, asked, lift_pending: false });
    true
}

/// A listening check's cap lifted. A level the listener set under the cap is theirs from now
/// on. A stream that plays on at the check's level goes to the level the listener last set for
/// the model (with none, back to where the DAC stood before the check), but never louder than
/// the DAC stood before the check on that control, nor than a channel the listener turned
/// lower during it; a lower level than the remembered one is remembered, so the next track
/// doesn't jump back up. Levels on controls nothing plays on now: with a level remembered, it
/// comes down to the lowest of them; with none, they are kept for the next stream on their
/// control.
///
/// A DAC the listener wants at full volume goes there again instead, and what was asked for
/// during the check isn't remembered: the level remembered is the one for when it is let go.
fn put_back_before(lifted: Option<ListenCap>) {
    let Some(ListenCap { uid, usb_id, name, model, cap, mut before, asked, .. }) = lifted else { return };
    let mut lv = levels();
    if lv.wants(&Dac { usb_id, name, model: model.clone() }) {
        {
            // (Where one not put at full level yet stood before the check: what it goes back to.)
            let mut u = usb_state();
            for on in before.into_iter().filter(|(control, ..)| lv.back(usb_id, control).is_none()) {
                u.take_unrestored(&model, &on.0);
                u.unrestored.push((model.clone(), on, cap));
            }
        }
        apply_fixed(&mut lv);
        return;
    }
    if let Some(p) = asked {
        let changed = usb_state().memory.set_volume(&model, p);
        if changed {
            save_volume_soon();
        }
    }
    let (remembered, live) = {
        let mut u = usb_state();
        (u.memory.volume(&model), u.volume_of(Some(&uid)))
    };
    if let Some((LiveVolume::Dac { handle, .. }, _)) = live {
        let was = before.iter().position(|(control, ..)| control == handle.control()).map(|i| before.remove(i));
        put_back_on(&handle, &model, remembered, was.as_ref().map(|(_, _, raws)| raws.as_slice()), cap);
    }
    if before.is_empty() {
        return;
    }
    // (Read again: putting the live control back may have lowered it.)
    let remembered = usb_state().memory.volume(&model);
    match remembered {
        Some(p) => {
            // (The quietest channel: a level set on every channel raises none of them.)
            let lowest = before.iter().map(|(_, scale, raws)| scale.at_most(raws.iter().copied().min().unwrap_or(i16::MIN))).min();
            if let Some(l) = lowest.filter(|&l| l < p) {
                log::info!("USB direct: the DAC stood at {l} % before the listening check: its remembered level comes down to it");
                let changed = usb_state().memory.set_volume(&model, l);
                if changed {
                    save_volume_soon();
                }
            }
        }
        None => {
            let mut u = usb_state();
            for levels in before {
                u.take_unrestored(&model, &levels.0);
                u.unrestored.push((model.clone(), levels, cap));
            }
        }
    }
}

/// [`put_back_before`] for the stream playing on `handle`: `was`, the levels on its control
/// before the check, where the cap held that one down.
fn put_back_on(handle: &Volume<Usbfs>, model: &str, remembered: Option<u32>, was: Option<&[i16]>, cap: u32) {
    let scale = handle.scale();
    let target = remembered.map(|p| scale.raw(p));
    // Levels that can't be read now can't be compared with what the listener did during the
    // check (a channel turned off may come back): left under the cap, where they are.
    let now = match handle.raws() {
        Ok(now) => now,
        Err(e) => {
            log::warn!("USB direct: reading the DAC's own volume after the listening check: {e}; left as it is");
            return;
        }
    };
    let levels = after_listening_check(target, was, &now, scale.raw(cap));
    let (Some(loudest), Some(quietest)) = (levels.iter().copied().max(), levels.iter().copied().min()) else { return };
    if let Err(e) = handle.set_raws(&levels) {
        log::warn!("USB direct: putting the DAC's own volume back after the listening check: {e}");
        return;
    }
    tell_volume(Some(Shown::Level(scale.percent(loudest))));
    // Below the level last set: the quietest channel's level is remembered (the next track sets
    // one level on every channel, so it raises none of them).
    if target.is_some_and(|t| quietest < t) {
        let p = scale.at_most(quietest);
        log::info!("USB direct: the DAC's own volume after the listening check is below the level last set: {p} % remembered (never louder than before or during the check)");
        let changed = usb_state().memory.set_volume(model, p);
        if changed {
            save_volume_soon();
        }
    }
}

/// A cap [`UsbState::take_pending_cap`] let go of: lifted now.
fn lift_pending_cap(lifted: Option<ListenCap>) {
    if lifted.is_some() {
        log::info!("USB direct: the unconfirmed native DSD stopped: the listening check's volume cap is lifted");
        put_back_before(lifted);
    }
}

/// The volume of the stream just started, and what the media session is to show for it: the
/// DAC's own where it has one on this path; else the player's (`software`: the level the
/// listener last left it at for this DAC model, which `playback` was started at; None = never
/// set, so full level and nothing scaled); else, for DoP, none that can move. True with it where
/// it is at full level because the listener wants the DAC there ([`Live::full`]).
fn live_volume(
    lv: &mut Levels,
    dac: &UsbDac<Usbfs>,
    si: &StreamInfo,
    at: &Dac,
    playback: &Playback,
    software: Option<u32>,
) -> (LiveVolume, bool, Shown) {
    let Dac { name, model, .. } = at;
    let gain = playback.volume();
    if let Some((volume, level, full)) = dac_volume(lv, dac, si, at) {
        // The DAC's own always wins, and the two never run together: whatever level the
        // player's was started at (a DAC that had none when it was last here), it lets go.
        if let Some(g) = gain.as_ref().filter(|_| software.is_some_and(|p| p < 100)) {
            g.set(1.0);
            log::info!("USB direct: {name} has a volume of its own now: the player's goes back to 100 %");
        }
        return (volume, full, if full { Shown::Fixed } else { Shown::Level(level) });
    }
    match gain {
        Some(gain) => {
            let percent = software.unwrap_or(100);
            let full = wants_full(lv, at);
            // (As it was started, unless a listening check began or ended since.)
            gain.set(if full { 1.0 } else { software_gain(percent) });
            if full {
                log::info!("USB direct: {name} is to be at full volume: nothing is scaled");
            } else if percent < 100 {
                let db = 20.0 * f64::from(gain.gain().max(1e-9)).log10();
                log::info!("USB direct: the player's volume at {percent} % ({db:.1} dB), as last set for {name}: the samples are scaled");
            } else {
                log::info!("USB direct: the player's volume at 100 %: nothing is scaled");
            }
            let shown = if full { Shown::Fixed } else { Shown::Level(percent) };
            (LiveVolume::Software { gain, percent: Arc::new(AtomicU32::new(percent)), model: model.to_string() }, full, shown)
        }
        None => {
            log::info!("USB direct: DSD bits can't be scaled: this plays at full level, with no volume from the player");
            (LiveVolume::Fixed, false, Shown::Fixed)
        }
    }
}

/// The DAC's own volume on the path of the stream just started (see
/// [`crate::usb_audio::volume`]), with its level in percent. If the user has set a level for
/// this DAC model through the app before, the DAC is set to it; otherwise its level is left as
/// it is. One the listener wants at full volume goes there (the last of the answer says so),
/// except under a listening check. None when the DAC has no volume of its own there.
fn dac_volume(lv: &mut Levels, dac: &UsbDac<Usbfs>, si: &StreamInfo, at: &Dac) -> Option<(LiveVolume, u32, bool)> {
    let Dac { usb_id, name, model } = at;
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
    let (remembered, cap) = {
        let mut u = usb_state();
        (u.memory.volume(model), u.cap_on(model))
    };
    if wants_full(lv, at) && hold_full(lv, at, &handle) {
        log::info!("USB direct: {name}'s own volume at 100 %, held there for the listener");
        return Some((LiveVolume::Dac { handle, model: model.clone() }, 100, true));
    }
    // A listening check: no louder than its cap from the first byte, and never louder than the
    // DAC stands now (turned down by hand, it stays there). The level remembered for the model
    // isn't touched; the one the DAC had is kept to put back after.
    // Channel by channel: one turned lower than the cap stays where it is.
    let capped = cap.map(|c| {
        let ceiling = handle.scale().raw(c);
        let now = handle.raws().ok();
        // (One at full level for the listener: the level it goes back to when it is let go.)
        let back = lv.back(*usb_id, handle.control()).map(|back| match remembered {
            Some(p) => vec![handle.scale().raw(p); back.len()],
            None => back.to_vec(),
        });
        if let Some(lc) = usb_state().listen_cap.as_mut().filter(|lc| lc.model == *model)
            && !lc.before.iter().any(|(control, ..)| control == handle.control())
            && let Some(raws) = &now
        {
            lc.before.push((handle.control().clone(), handle.scale(), back.unwrap_or_else(|| raws.clone())));
        }
        match now {
            Some(raws) => {
                let want: Vec<i16> = raws.iter().map(|&r| r.min(ceiling)).collect();
                if want != raws
                    && let Err(e) = handle.set_raws(&want)
                {
                    log::warn!("USB direct: holding {name}'s own volume under {c} % for the listening check: {e}");
                }
                handle.scale().percent(want.iter().copied().max().unwrap_or(ceiling))
            }
            None => {
                // Levels that can't be read can't be put back: nothing is written, and a native
                // stream under the check doesn't start (see `play_direct`), as its volume isn't
                // read back under the cap either.
                log::warn!("USB direct: {name}'s own volume can't be read: not touched for the listening check");
                c
            }
        }
    });
    let level = match capped {
        Some(p) => p,
        None => match remembered {
            Some(p) => {
                // (Only when it differs: most tracks start with the DAC already there.)
                if handle.raw().ok() != Some(handle.scale().raw(p))
                    && let Err(e) = handle.set(p)
                {
                    log::warn!("USB direct: setting {name}'s own volume to {p} %: {e}");
                }
                p
            }
            None => {
                // (Levels a listening check found the DAC at, and couldn't put back then.)
                let unrestored = usb_state().take_unrestored(model, handle.control());
                // As a check's end puts levels back: none louder than the DAC stands now where
                // it was turned below the cap; none at all where it can't be read.
                let levels = unrestored.and_then(|(raws, cap)| {
                    handle.raws().ok().map(|now| after_listening_check(None, Some(&raws), &now, handle.scale().raw(cap)))
                });
                if let Some(raws) = levels
                    && let Err(e) = handle.set_raws(&raws)
                {
                    log::warn!("USB direct: putting {name}'s own volume back as it was before the listening check: {e}");
                }
                match handle.get() {
                    Ok(p) => p,
                    Err(e) => {
                        log::warn!("USB direct: reading {name}'s own volume: {e}");
                        return None;
                    }
                }
            }
        },
    };
    let db = volume_to_db(handle.scale().raw(level)).map_or("silence".to_string(), |d| format!("{d:.1} dB"));
    log::info!(
        "USB direct: {name}'s own volume at {level} % ({db}){}",
        if remembered.is_some() { ", as last set for it" } else { ", as found" }
    );
    Some((LiveVolume::Dac { handle, model: model.clone() }, level, false))
}

/// The listener wants this DAC at full volume, and no listening check runs on it: the check's
/// cap is there for the listener's ears, and comes first.
fn wants_full(lv: &Levels, at: &Dac) -> bool {
    lv.wants(at) && usb_state().cap_on(&at.model).is_none()
}

/// The DAC's own volume to full level (see [`Fixed::hold`]).
fn hold_full(lv: &mut Levels, at: &Dac, handle: &Volume<Usbfs>) -> bool {
    let before = usb_state().unrestored(&at.model, handle.control());
    let full = lv.hold(at, handle, before);
    if full {
        // (Kept with the hold now.)
        usb_state().take_unrestored(&at.model, handle.control());
    }
    full
}

/// Before a stream starts on alt `on` (interface, alt setting) of a DAC the listener wants at
/// full volume: its own volume goes there now, so the first sample already plays at it (a stream
/// like the last one has no lead-in to do it under). True when it is to be at full level, also
/// for a DAC with no volume of its own. ([`live_volume`] looks again once the stream runs.)
/// And one still at full level that is no longer to be there goes back first.
fn full_before_start(lv: &mut Levels, dac: &UsbDac<Usbfs>, on: (u8, u8), at: &Dac) -> bool {
    settle(lv);
    if !wants_full(lv, at) {
        return false;
    }
    if let Ok(Some(handle)) = dac.volume_beforehand(on.0, on.1) {
        hold_full(lv, at, &handle);
    }
    true
}

/// See [`Fixed::settle`].
fn settle(lv: &mut Levels) {
    let pending = lv.settle(|model| usb_state().memory.volume(model), |model| usb_state().cap_on(model));
    leave_to_check(pending);
}

/// A listening check puts these levels back as it ends, unless it noted some itself.
fn leave_to_check(pending: Vec<Pending>) {
    let mut u = usb_state();
    for p in pending {
        if let Some(lc) = u.listen_cap.as_mut().filter(|lc| lc.model == p.dac.model)
            && !lc.before.iter().any(|(control, ..)| *control == p.control)
        {
            lc.before.push((p.control, p.scale, p.levels));
        }
    }
}

/// The USB DACs, by name and model ([`Dac::id`]), the listener wants at full volume: all of them,
/// those not named are let go, and another DAC of the same name isn't one of them. One our driver
/// plays on goes to full level now: the DAC's own volume, or, where it has none, the player's,
/// which then scales nothing. Nothing moves it from there: not the volume keys, the system's
/// volume panel, the app or its remotes ([`set_volume`]); only a listening check's cap comes
/// before it. One let go is back at the level the listener last set for the model, else where it
/// stood before, never louder than it was held.
///
/// Only a playback on our own driver ever looks here, so an output of Android's (the speaker,
/// headphones, Bluetooth, a DAC played through Android) keeps Android's volume, whatever name a
/// restored settings backup brings.
pub fn set_fixed_volume_outputs(dacs: HashSet<String>) {
    let mut lv = levels();
    let pending = lv.set(dacs, |model| usb_state().memory.volume(model), |model| usb_state().cap_on(model));
    leave_to_check(pending);
    apply_fixed(&mut lv);
}

/// The playbacks on our driver as the listener's choice of full volume has them now, and the
/// media session with them. (The DACs let go are down already: [`Fixed::set`].)
fn apply_fixed(lv: &mut Levels) {
    let live: Vec<_> = {
        let u = usb_state();
        u.live.iter().filter_map(|l| Some((l.failure.clone(), l.dac.clone(), l.volume.clone()?, l.full))).collect()
    };
    let mut changed = false;
    for (id, at, volume, was) in live {
        let full = match &volume {
            _ if was => lv.wants(&at),
            LiveVolume::Dac { handle, .. } => wants_full(lv, &at) && hold_full(lv, &at, handle),
            LiveVolume::Software { .. } => wants_full(lv, &at),
            LiveVolume::Fixed => false,
        };
        if full == was {
            continue;
        }
        if let LiveVolume::Software { gain, percent, .. } = &volume {
            gain.set(if full { 1.0 } else { software_gain(percent.load(Ordering::Acquire)) });
        }
        log::info!("USB direct: {}: {}", at.name, if full { "held at full volume" } else { "its volume can be set again" });
        if let Some(l) = usb_state().live.iter_mut().find(|l| Arc::ptr_eq(&l.failure, &id)) {
            l.full = full;
        }
        changed = true;
    }
    if !changed {
        return;
    }
    let now = usb_state().volume_of(None);
    // (A level that can't be read: the session stays at full, where no key turns anything up.)
    if let Some(v) = now.and_then(|(volume, full)| level_of(&volume, full)) {
        tell_volume(Some(if v.kind == VolumeKind::Fixed { Shown::Fixed } else { Shown::Level(v.percent) }));
    }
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
/// The volume set and the level it was set to (below `percent` while a listening check holds
/// the DAC under its cap), or None when there is none to set (also DoP's fixed one, and one the
/// listener wants at full level) or the DAC refused.
fn set_volume(_levels: &Levels, uid: Option<&str>, percent: u32) -> Option<(LiveVolume, u32)> {
    let percent = percent.min(100);
    let (volume, full) = usb_state().volume_of(uid)?;
    if full {
        return None;
    }
    match &volume {
        LiveVolume::Dac { handle, model } => {
            // While a listening check holds the model: no louder than its cap, and the level
            // isn't remembered (it is the check's, not the listener's).
            let cap = usb_state().cap_on(model);
            let set = cap.map_or(percent, |c| percent.min(c));
            if let Err(e) = handle.set(set) {
                log::warn!("USB direct: setting the DAC's own volume to {set} %: {e}");
                return None;
            }
            if cap.is_some() {
                if set < percent {
                    log::info!("USB direct: the DAC's own volume held at {set} % while the listening check runs");
                } else if let Some(lc) = usb_state().listen_cap.as_mut().filter(|c| c.model == *model) {
                    lc.asked = Some(percent);
                }
            } else if usb_state().memory.set_volume(model, percent) {
                save_volume_soon();
            }
            return Some((volume, set));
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
    Some((volume, percent))
}

/// The level a volume stands at now, as the app and the media session show it (`full`: held at
/// full level for the listener).
fn level_of(volume: &LiveVolume, full: bool) -> Option<OutputVolume> {
    Some(match volume {
        _ if full => OutputVolume { percent: 100, kind: VolumeKind::Fixed },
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
/// 100 %), else, for DoP on such a DAC, full level that can't be changed; as neither can one the
/// listener wants at full volume. None for any other output.
pub fn output_volume(uid: &str) -> Option<OutputVolume> {
    let (volume, full) = usb_state().volume_of(Some(uid))?;
    level_of(&volume, full)
}

/// Set the volume of output `uid` (see [`output_volume`]) from the app; the media session
/// follows. False when there is none to set.
pub fn set_output_volume(uid: &str, percent: u32) -> bool {
    let lv = levels();
    let Some((volume, _)) = set_volume(&lv, Some(uid), percent) else { return false };
    tell_volume(Some(Shown::Level(level_of(&volume, false).map_or(percent.min(100), |v| v.percent))));
    true
}

/// The latest level the media session asked for (the volume keys, the system's volume panel),
/// and whether a thread is applying it: the requests are applied in turn, the last one winning,
/// off Android's main thread (each is a control transfer to the DAC).
static SYSTEM_VOLUME: Mutex<(Option<u32>, bool)> = Mutex::new((None, false));

/// PlaybackService: the volume keys or the system's volume panel set the volume (the DAC's own,
/// or the player's) to `percent`. (Told back only when it was set lower, under a listening
/// check's cap: the session already shows what it asked for, and the next step counts from
/// what it shows.)
#[unsafe(no_mangle)]
pub extern "system" fn Java_dev_local_hifi_PlaybackService_nativeSetVolume(_env: JNIEnv, _class: JClass, percent: jint) {
    let mut g = SYSTEM_VOLUME.lock().unwrap_or_else(|p| p.into_inner());
    g.0 = Some(percent.clamp(0, 100) as u32);
    if g.1 {
        return;
    }
    g.1 = true;
    let spawned = std::thread::Builder::new().name("usb-volume".into()).spawn(|| {
        let mut corrected = false;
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
            // (Held until it is told back, too: a DAC put at full level meanwhile says so after.)
            let lv = levels();
            let applied = set_volume(&lv, None, next).map(|(_, set)| set);
            // A level held under a listening check's cap is told back, unless a newer request
            // already waits (it says its own); one told is followed by the level that ends up
            // set, so the session never keeps a correction a later request overtook.
            // (Nor once what played has stopped: the keys went back to Android's volume.)
            let newer = SYSTEM_VOLUME.lock().unwrap_or_else(|p| p.into_inner()).0.is_some() || !usb_state().has_volume();
            match applied {
                Some(set) if set < next && !newer => {
                    tell_volume(Some(Shown::Level(set)));
                    corrected = true;
                }
                Some(set) if corrected && !newer => {
                    tell_volume(Some(Shown::Level(set)));
                    corrected = false;
                }
                _ => {}
            }
        }
    });
    if let Err(e) = spawned {
        g.1 = false;
        log::warn!("USB direct: no thread for the volume ({e})");
    }
}

// ---------------------------------------------------------------------------------------------
// Native rate on Android's own outputs
// ---------------------------------------------------------------------------------------------

/// The user's native-rate mode ([`Mode::to_u8`]); Auto until the app says.
static NATIVE_MODE: AtomicU8 = AtomicU8::new(1);
/// Outputs and rates found not native (or float only) in this run.
static NATIVE_CACHE: LazyLock<Mutex<native_rate::Cache>> = LazyLock::new(Default::default);

fn native_cache() -> std::sync::MutexGuard<'static, native_rate::Cache> {
    NATIVE_CACHE.lock().unwrap_or_else(|p| p.into_inner())
}

/// Set the native-rate mode: "off", "auto" or "always" (anything else is auto). The next
/// playback goes by it; the app restarts what plays. A change forgets what earlier tries
/// found, so the new mode gets a fresh look.
pub fn set_native_rate(mode: &str) {
    let m = Mode::parse(mode);
    let old = Mode::from_u8(NATIVE_MODE.swap(m.to_u8(), Ordering::AcqRel));
    if old != m {
        native_cache().clear();
    }
    log::info!("Native rate: mode {}", m.name());
}

/// How a native-rate try ended.
enum NativeTry {
    Playing(Box<Player>),
    /// Play through the mixer path. `hardware`: the output's real configuration, if a stream
    /// opened and Android reported it.
    Mixer { hardware: Option<Hardware> },
}

/// The native stream's data callback: the same rendering as the mixer path's. `io` holds the
/// IoContext's address, set before the stream starts.
fn native_data(io: Arc<AtomicUsize>) -> aaudio::DataFn {
    Box::new(move |data, frames| {
        let addr = io.load(Ordering::Acquire);
        if addr == 0 {
            // (Never: the stream starts only after the address is in.)
            return;
        }
        // SAFETY: `io` is boxed and outlives the stream (the player's field order); AAudio
        // hands a buffer of `frames` frames in the stream's format, checked to be ours.
        let io = unsafe { &*(addr as *const IoContext) };
        let len = frames.max(0) as usize * io.channels * io.format.bytes();
        let bytes = unsafe { std::slice::from_raw_parts_mut(data as *mut u8, len) };
        io.playback.shared().render(&mut [OutBuf { data: bytes, channels: io.channels, format: io.format }]);
    })
}

/// The native stream's error callback: note the failure and pause (the player reports it);
/// never stop or close the stream from here.
fn native_error(io: Arc<AtomicUsize>, failure: Arc<Mutex<Option<UserError>>>) -> aaudio::ErrorFn {
    Box::new(move |code| {
        let text = aaudio::result_text(code);
        log::warn!("Native rate: the stream failed: {text}");
        let e = if code == ndk_sys::AAUDIO_ERROR_DISCONNECTED {
            UserError::DeviceUnplugged
        } else {
            UserError::OutputFailed { detail: text }
        };
        *failure.lock().unwrap_or_else(|p| p.into_inner()) = Some(e);
        let addr = io.load(Ordering::Acquire);
        if addr != 0 {
            // SAFETY: as in `native_data`.
            unsafe { &*(addr as *const IoContext) }.playback.set_paused(true);
        }
    })
}

impl Player {
    /// Play at the track's own rate on one of Android's own outputs, where the mode and the
    /// output allow and Android goes along (see [`crate::native_rate`]). Whatever goes wrong
    /// only sends the playback to the mixer path, as before: logged, never an error.
    fn try_native(device: &Device, info: &DeviceInfo, android_id: i32, track: &Arc<Track>, opts: &PlayOptions) -> NativeTry {
        let name = info.name.trim();
        let rate = track.sample_rate;
        // (Bit-perfect mode: Always, which still falls back where Android reports another rate.)
        let mode = if opts.bit_perfect_mode { Mode::Always } else { Mode::from_u8(NATIVE_MODE.load(Ordering::Acquire)) };
        let sdk = sdk();
        let dop = output::wire_dsd_rate(track, opts).is_some();
        let upsampling = matches!(opts.dsp.upsample, Upsample::UpTo(_));
        let allowed = native_rate::eligible(info.transport, !info.bit_perfect.is_empty(), dop, upsampling, rate)
            .and_then(|()| native_rate::should_try(mode, sdk, aaudio::can_report_hardware(sdk)));
        if let Err(why) = allowed {
            log::info!("Native rate: not tried on {name} (id {android_id}): {why}");
            return NativeTry::Mixer { hardware: None };
        }
        let Some(mut format) = native_cache().first_format(android_id, rate) else {
            log::info!("Native rate: not tried on {name} (id {android_id}): found not native at {rate} Hz before");
            return NativeTry::Mixer { hardware: None };
        };
        let mixer_note = if info.mixer_rate != rate {
            format!("the mixer path: we resample to {} Hz ourselves", info.mixer_rate)
        } else {
            "the mixer path, as before".to_string()
        };

        let io_addr = Arc::new(AtomicUsize::new(0));
        let failure = Arc::new(Mutex::new(None));
        let mut seen: Option<Hardware> = None;
        let (stream, confirmed, hardware) = loop {
            log::info!(
                "Native rate: {name} (id {android_id}): asked {rate} Hz {} (mode {}, SDK {sdk})",
                native_rate::format_name(format.aaudio()),
                mode.name()
            );
            let config = aaudio::Config { device_id: android_id, rate, channels: 2, format: format.aaudio() };
            let opened = aaudio::open(&config, native_data(io_addr.clone()), native_error(io_addr.clone(), failure.clone()));
            // The device id is only a request: on another output, what the stream and its
            // hardware report say nothing of this one (nothing learned, nothing seen). (0 is
            // AAUDIO_UNSPECIFIED: Android didn't say, which isn't a different output.)
            if let Some(routed) = opened.as_ref().ok().map(|s| s.device_id()).filter(|&d| d > 0 && d != android_id) {
                log::info!("Native rate: Android routed the stream to device {routed}, not {android_id}");
                log::info!("Native rate: fallback: not the output asked for ({mixer_note})");
                return NativeTry::Mixer { hardware: seen };
            }
            let hardware = opened.as_ref().ok().and_then(|s| s.hardware(sdk));
            seen = hardware.or(seen);
            let got = match &opened {
                Ok(s) => {
                    let g = Got { rate: s.sample_rate(), format: s.format() };
                    log::info!(
                        "Native rate: got {} Hz {} {} ch; hardware {}",
                        g.rate,
                        native_rate::format_name(g.format),
                        s.channel_count(),
                        native_rate::hardware_text(hardware, sdk)
                    );
                    Ok(g)
                }
                Err(e) => {
                    log::info!("Native rate: the stream didn't open: {e}");
                    Err(e.clone())
                }
            };
            let decision = native_rate::decide(&Asked { mode, sdk, rate, format }, got, hardware);
            native_cache().learn(android_id, rate, format, opened.is_ok(), &decision);
            match (decision, opened) {
                (Decision::Keep { confirmed }, Ok(stream)) => break (stream, confirmed, hardware),
                (Decision::TryFloat(why), _) => {
                    log::info!("Native rate: {why}; trying float");
                    format = Format::Float;
                }
                (Decision::NotNative(why) | Decision::Fallback(why), _) => {
                    log::info!("Native rate: fallback: {why} ({mixer_note})");
                    return NativeTry::Mixer { hardware: seen };
                }
                // (Never: only a stream that opened is kept.)
                (Decision::Keep { .. }, Err(e)) => {
                    log::info!("Native rate: fallback: {e} ({mixer_note})");
                    return NativeTry::Mixer { hardware: seen };
                }
            }
        };
        if confirmed {
            log::info!("Native rate: kept, confirmed by Android");
        } else if sdk < native_rate::HARDWARE_SDK {
            log::info!("Native rate: kept unconfirmed ({} doesn't report the hardware rate; mode {})", native_rate::android_version(sdk), mode.name());
        } else {
            log::info!("Native rate: kept unconfirmed (Android didn't report the hardware rate; mode {})", mode.name());
        }

        let fallback = |why: String| {
            log::info!("Native rate: fallback: {why} ({mixer_note})");
            NativeTry::Mixer { hardware: seen }
        };
        // The device runs at the track's rate: plan for exactly that, shared (upsampling and
        // processing then work as they do anywhere, at that rate).
        let opts_eff = PlayOptions { exclusive: false, ..opts.clone() };
        let plan = match output::plan(track, &opts_eff, &[RateRange::exact(rate as f64)], &info.name, false, &crate::channels::default_layout(2)) {
            Ok(p) => p,
            Err(e) => return fallback(format!("planning: {e:#}")),
        };
        if (plan.target - rate as f64).abs() >= 0.5 {
            return fallback(format!("the plan wants {} Hz", plan.target));
        }
        let out_format = format.out_format();
        let playback = match Playback::new(track.clone(), &opts_eff, &plan, rate as f64) {
            Ok(p) => p,
            Err(e) => return fallback(format!("setting up the playback: {e:#}")),
        };
        let channels = 2usize;
        let io = Box::new(IoContext { playback, format: out_format, channels });
        io_addr.store(&*io as *const IoContext as usize, Ordering::Release);
        let (bits, float) = native_rate::physical_bits(hardware, format);
        let physical = StreamFormat {
            sample_rate: rate as f64,
            bits,
            float,
            channels: hardware.map_or(channels as u32, |h| if h.channels > 0 { h.channels } else { channels as u32 }),
            non_mixable: false,
        };
        let mut path = output::signal_path(track, &opts_eff, &plan, rate as f64, Some(physical), out_format, false, info.transport);
        path.native_rate = Some(NativeRate { confirmed });
        // Integers go to Android, but nothing proves its mixer stays out of the way: shown as
        // through the HAL, not "integer, direct".
        path.integer_mode = false;
        if let Err(e) = stream.request_start() {
            // The stream closes (no callback after that) before the state it would read.
            drop(stream);
            drop(io);
            return fallback(format!("starting the stream: {e}"));
        }
        NativeTry::Playing(Box::new(Player {
            device: device.clone(),
            out: Out::Native(stream),
            io,
            failure,
            unplugged: Arc::new(AtomicBool::new(false)),
            released: false,
            path,
        }))
    }

    pub fn start(device: Device, track: Arc<Track>, opts: &PlayOptions) -> Result<Self> {
        let info = device.info()?;
        let mut claimed = false;
        if let Some(usb) = info.usb.clone().filter(|_| opts.exclusive) {
            let refused = usb_state().through_android(&usb);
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
        // (Native DSD was asked for and our driver isn't playing: PCM, never DoP.)
        // A DSD file opened for the native wire, or PCM to be encoded for it (our driver didn't
        // get the DAC: no access, or it couldn't claim it): the app plays it again as PCM. Planned without DoP, it would only
        // fail as DoP refused.
        if opts.native_dsd && output::wire_dsd_rate(&track, opts).is_some() {
            let dsd = output::wire_dsd_rate(&track, opts).map_or_else(|| "DSD".to_string(), crate::dsd::dsd_name);
            return Err(UserError::NativeRefused { device: info.name.trim().to_string(), dsd, remembered: false }.into());
        }
        let seen = match Self::try_native(&device, &info, android_id, &track, opts) {
            NativeTry::Playing(p) => return Ok(*p),
            NativeTry::Mixer { hardware } => hardware,
        };
        let dop_ok = !opts.native_dsd && output::wire_dsd_rate(&track, opts).is_some_and(|r| android_dop(&info, r));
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
        log::info!(
            "Android mixer: {} (id {android_id}): {rate} Hz {} for a {} Hz track ({}){}",
            info.name.trim(),
            native_rate::format_name(aaudio_format),
            track.sample_rate,
            if bit_perfect {
                "bit-perfect"
            } else if rate != track.sample_rate {
                "we resample"
            } else {
                "same rate"
            },
            seen.map_or(String::new(), |h| format!("; hardware {} (as the native try saw it)", h.describe())),
        );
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
            (had_volume && !st.has_volume(), st.take_pending_cap())
        };
        let (volume_gone, pending) = volume_gone;
        if volume_gone {
            tell_volume_gone();
        }
        lift_pending_cap(pending);
        log::info!("USB direct: paused a long while: the stream stops, the DAC goes back to Android in {} s", IDLE_RELEASE.as_secs());
        u.stop();
        self.released = true;
        true
    }

    /// Another app is to be heard now (a call): give the output back, as [`Player::release_output`]
    /// does, and also one whose bit-perfect mixer Android keeps for us alone: while our stream
    /// runs there, even paused, Android may leave other sound out of it. True if it was given
    /// back now.
    pub fn yield_output(&mut self) -> bool {
        let Out::Android { stream, android_id, bit_perfect: true } = &mut self.out else { return self.release_output() };
        if self.released || self.failure.lock().unwrap().is_some() {
            return false;
        }
        self.io.playback.set_paused(true);
        let _ = stream.request_stop();
        clear_bit_perfect(*android_id);
        self.released = true;
        true
    }

    /// Loaded paused during a call, through Android: the stream stops, and Play starts the track
    /// anew, on the output as the listener set it.
    pub fn let_go(&mut self) {
        self.io.playback.set_paused(true);
        match &mut self.out {
            Out::Android { stream, .. } => {
                let _ = stream.request_stop();
            }
            Out::Native(stream) => {
                stream.request_stop();
            }
            Out::Usb(_) => {
                self.release_output();
                return;
            }
        }
        self.released = true;
    }

    /// The output was given back: in a long pause ([`Player::release_output`]), or for another
    /// app ([`Player::yield_output`], [`Player::let_go`]).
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
                // (Given back already: the mixer may be the next playback's by now.)
                if *bit_perfect && !self.released {
                    clear_bit_perfect(*android_id);
                }
                // Then the stream closes (its field drops first), then `io` joins the render thread.
            }
            Out::Native(stream) => {
                // Then it closes, as above, before `io` drops.
                stream.request_stop();
            }
            Out::Usb(u) => {
                let volume_gone = {
                    let mut st = usb_state();
                    let had_volume = st.live.iter().any(|l| Arc::ptr_eq(&l.failure, &self.failure) && l.volume.is_some());
                    st.live.retain(|l| !Arc::ptr_eq(&l.failure, &self.failure));
                    st.released.retain(|l| !Arc::ptr_eq(&l.failure, &self.failure));
                    st.memory.save();
                    (had_volume && !st.has_volume(), st.take_pending_cap())
                };
                let (volume_gone, pending) = volume_gone;
                lift_pending_cap(pending);
                // (The next track's stream, if one follows, tells it again: the app waits a
                // moment before giving the keys back to Android's volume.)
                if volume_gone {
                    tell_volume_gone();
                }
                // The stream stops here, before `io` drops (after a release it is gone
                // already, and the DAC parked: nothing left to do).
                u.stop();
            }
        }
    }
}
