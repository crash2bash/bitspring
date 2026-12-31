//! Android system integration, over JNI to `PlaybackService.kt`:
//! - a foreground "media playback" service, so Android keeps us running with the screen off;
//! - its media notification / lock-screen player (MediaSession), whose buttons and headphone
//!   keys come back here as [`Java_dev_local_hifi_PlaybackService_nativeCommand`];
//! - the music folders, the system's folder picker for adding more, and the moment storage
//!   permission is granted (library rescan);
//! - the `log` messages, to logcat under the tag `BitSpring` (`adb logcat -s BitSpring`).
//!   The last of them stay in memory too: [`output_log`] hands them to a tester without adb.
//!
//! Same shape as `apple_media.rs` and `windows_media.rs`, so `lib.rs` drives both the same way.

use std::sync::atomic::Ordering;
use std::sync::{Mutex, OnceLock, mpsc};
use std::time::{Instant, SystemTime};

use jni::objects::{JClass, JObject, JString, JValue};
use jni::sys::{jdouble, jint};
use jni::{JNIEnv, JavaVM};
use tauri::{AppHandle, Manager};

use crate::AppState;
use crate::log_ring::{self, LogRing};

const SERVICE: &str = "dev.local.hifi.PlaybackService";

pub struct TrackInfo {
    pub title: String,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub duration: f64,
    pub cover: Option<Vec<u8>>,
    /// It is loaded paused (another output picked during a pause).
    pub paused: bool,
    /// A network player plays it, which the phone only steers.
    pub network: bool,
}

pub(crate) fn with_env<R>(f: impl FnOnce(&mut JNIEnv, &JObject) -> jni::errors::Result<R>) -> Option<R> {
    let ctx = ndk_context::android_context();
    // SAFETY: ndk-context holds the process's JavaVM and a global ref to the app Context.
    let vm = unsafe { JavaVM::from_raw(ctx.vm().cast()) }.ok()?;
    let mut env = vm.attach_current_thread_permanently().ok()?;
    let context = unsafe { JObject::from_raw(ctx.context().cast()) };
    let r = env.with_local_frame(32, |env| f(env, &context));
    if env.exception_check().unwrap_or(false) {
        let _ = env.exception_describe();
        let _ = env.exception_clear();
    }
    r.map_err(|e| log::warn!("JNI: {e}")).ok()
}

/// `log` to logcat, tag "BitSpring": the app's and the engine's messages from Info up
/// (Debug for the USB driver), other crates' from Warn up. The engine's output diagnostics
/// also go to [`RING`] ([`log_ring::shareable`]), without URLs and paths ([`log_ring::scrub`]):
/// nothing there names what the user listens to.
struct Logcat;

/// What the logger wrote last of the engine's output diagnostics, with the time and level: the
/// output log a tester sends us.
/// About 2000 lines of a session with a USB DAC is a few plug-ins and track changes.
static RING: Mutex<LogRing> = Mutex::new(LogRing::new(2000, 300_000));

#[link(name = "log")]
unsafe extern "C" {
    fn __android_log_write(prio: std::ffi::c_int, tag: *const std::ffi::c_char, text: *const std::ffi::c_char) -> std::ffi::c_int;
}

impl log::Log for Logcat {
    fn enabled(&self, m: &log::Metadata) -> bool {
        let t = m.target();
        m.level() <= log::Level::Warn
            || (t.starts_with("hifi") && m.level() <= log::Level::Info)
            || ((t.starts_with("hifi_engine::usb_audio") || t.starts_with("hifi_engine::android_out")) && m.level() <= log::Level::Debug)
    }

    fn log(&self, r: &log::Record) {
        if !self.enabled(r.metadata()) {
            return;
        }
        // android/log.h: ANDROID_LOG_VERBOSE 2 … ERROR 6.
        let prio = match r.level() {
            log::Level::Error => 6,
            log::Level::Warn => 5,
            log::Level::Info => 4,
            log::Level::Debug => 3,
            log::Level::Trace => 2,
        };
        let text = if r.target().starts_with("hifi") { r.args().to_string() } else { format!("{}: {}", r.target(), r.args()) };
        if log_ring::shareable(r.target()) {
            remember(r.level(), &text);
        }
        let Ok(text) = std::ffi::CString::new(text.replace('\0', " ")) else { return };
        // SAFETY: both are NUL-terminated strings that live through the call.
        unsafe { __android_log_write(prio, c"BitSpring".as_ptr(), text.as_ptr()) };
    }

    fn flush(&self) {}
}

static LOGCAT: Logcat = Logcat;

/// One line into [`RING`]: "13:05:09.042 I text". Made before the lock is taken.
fn remember(level: log::Level, text: &str) {
    let now = SystemTime::now().duration_since(SystemTime::UNIX_EPOCH).unwrap_or_default();
    let letter = match level {
        log::Level::Error => 'E',
        log::Level::Warn => 'W',
        log::Level::Info => 'I',
        log::Level::Debug => 'D',
        log::Level::Trace => 'V',
    };
    let line = format!("{} {letter} {}", log_ring::clock(now), log_ring::scrub(text));
    RING.lock().unwrap_or_else(|e| e.into_inner()).push(line);
}

/// The output log: which app and device this is, then the logger's last lines, oldest first.
/// What a tester sends us when the sound isn't right and there is no adb at hand.
pub fn output_log(version: &str) -> String {
    // (Before the ring's lock: a JNI failure logs, and that takes the lock.)
    let device = with_env(|env, _| {
        let mut build = |class: &str, field: &str| -> jni::errors::Result<String> {
            let v = env.get_static_field(class, field, "Ljava/lang/String;")?.l()?;
            Ok(if v.is_null() { "?".into() } else { env.get_string(&v.into())?.into() })
        };
        let maker = build("android/os/Build", "MANUFACTURER")?;
        let model = build("android/os/Build", "MODEL")?;
        let device = build("android/os/Build", "DEVICE")?;
        let firmware = build("android/os/Build", "DISPLAY")?;
        let release = build("android/os/Build$VERSION", "RELEASE")?;
        let sdk = env.get_static_field("android/os/Build$VERSION", "SDK_INT", "I")?.i()?;
        Ok(format!("Device: {maker} {model} ({device})\nAndroid: {release} (SDK {sdk})\nFirmware: {firmware}"))
    })
    .unwrap_or_else(|| "Device: unknown (Android didn't say)".into());
    let (count, lines) = {
        let ring = RING.lock().unwrap_or_else(|e| e.into_inner());
        (ring.len(), ring.text())
    };
    format!("BitSpring output log\nApp: {version}\n{device}\nLines: {count} (the last ones; times are UTC)\n\n{lines}")
}

/// Send `log` messages to logcat. First thing at start-up; once is enough.
pub fn init_logging() {
    if log::set_logger(&LOGCAT).is_ok() {
        log::set_max_level(log::LevelFilter::Debug);
    }
}

/// Our own classes must come from the app's class loader: a native thread only sees the
/// system's.
fn service_class<'a>(env: &mut JNIEnv<'a>, context: &JObject) -> jni::errors::Result<JClass<'a>> {
    let loader = env.call_method(context, "getClassLoader", "()Ljava/lang/ClassLoader;", &[])?.l()?;
    let name = env.new_string(SERVICE)?;
    let class = env.call_method(&loader, "loadClass", "(Ljava/lang/String;)Ljava/lang/Class;", &[JValue::Object(&name)])?.l()?;
    Ok(JClass::from(class))
}

/// The app's languages, best first, as BCP 47 tags ("ru-RU", "zh-Hant-TW"): a language
/// picked for this app in Android's settings comes first, else the system's list.
pub fn locales() -> Vec<String> {
    with_env(|env, ctx| {
        let res = env.call_method(ctx, "getResources", "()Landroid/content/res/Resources;", &[])?.l()?;
        let conf = env.call_method(&res, "getConfiguration", "()Landroid/content/res/Configuration;", &[])?.l()?;
        let list = env.call_method(&conf, "getLocales", "()Landroid/os/LocaleList;", &[])?.l()?;
        let tags = env.call_method(&list, "toLanguageTags", "()Ljava/lang/String;", &[])?.l()?;
        let tags: String = env.get_string(&tags.into())?.into();
        Ok(tags.split(',').map(str::trim).filter(|t| !t.is_empty()).map(String::from).collect())
    })
    .unwrap_or_default()
}

/// The app's cache folder (downloaded updates go there).
#[cfg(feature = "updater")]
pub fn cache_dir() -> Option<std::path::PathBuf> {
    with_env(|env, ctx| {
        let dir = env.call_method(ctx, "getCacheDir", "()Ljava/io/File;", &[])?.l()?;
        let p = env.call_method(&dir, "getAbsolutePath", "()Ljava/lang/String;", &[])?.l()?;
        let p: String = env.get_string(&p.into())?.into();
        Ok(std::path::PathBuf::from(p))
    })
}

/// Whether the app may install apps. False: it may not yet, and Android's settings page for
/// that was opened instead.
#[cfg(feature = "updater")]
pub fn install_allowed() -> bool {
    with_env(|env, ctx| {
        let class = updater_class(env, ctx)?;
        env.call_static_method(class, "allowed", "(Landroid/content/Context;)Z", &[JValue::Object(ctx)])?.z()
    })
    .unwrap_or(false)
}

/// Open Android's installer for the APK at `path`. False: the app may not install apps yet,
/// and Android's settings page for that was opened instead.
#[cfg(feature = "updater")]
pub fn install_apk(path: &str) -> bool {
    with_env(|env, ctx| {
        let class = updater_class(env, ctx)?;
        let path = env.new_string(path)?;
        env.call_static_method(
            class,
            "install",
            "(Landroid/content/Context;Ljava/lang/String;)Z",
            &[JValue::Object(ctx), JValue::Object(&path)],
        )?
        .z()
    })
    .unwrap_or(false)
}

/// Our Kotlin `Updater`, through the app's class loader (a native thread's default one can't
/// see app classes).
#[cfg(feature = "updater")]
fn updater_class<'a>(env: &mut jni::JNIEnv<'a>, ctx: &JObject) -> jni::errors::Result<JClass<'a>> {
    let loader = env.call_method(ctx, "getClassLoader", "()Ljava/lang/ClassLoader;", &[])?.l()?;
    let name = env.new_string("dev.local.hifi.Updater")?;
    let class = env.call_method(&loader, "loadClass", "(Ljava/lang/String;)Ljava/lang/Class;", &[JValue::Object(&name)])?.l()?;
    Ok(JClass::from(class))
}

/// The folders the library always scans: the whole of every storage the phone has mounted
/// (internal, then each card or USB drive: what Android lets us read of it, music only without
/// "All files access"), less `library::SYSTEM_FOLDERS`, and last the app's own Music folder under
/// Android/data (always readable, reachable over USB). The user adds more with
/// [`pick_folder`] and skips what shouldn't be in the library.
///
/// The storages are found from the app's own folders on them (`getExternalFilesDirs`, one per
/// storage it may write to, on every Android version we run on): ".../Android/data/<app>/files"
/// less everything from "/Android/". On Android 11 and later, also every mounted volume
/// [`StorageManager`](mounted_volumes) lists: a USB drive gets no app folder, but all-files
/// access reads it.
pub fn music_dirs() -> Vec<String> {
    // (Asked apart: a failure there loses the USB drives, not the phone's own storages.)
    let volumes = with_env(mounted_volumes).unwrap_or_default();
    with_env(|env, ctx| {
        let mut out = Vec::new();
        let path = |env: &mut JNIEnv, f: &JObject| -> jni::errors::Result<Option<String>> {
            if f.is_null() {
                return Ok(None);
            }
            let p = env.call_method(f, "getAbsolutePath", "()Ljava/lang/String;", &[])?.l()?;
            Ok(Some(env.get_string(&p.into())?.into()))
        };
        let dirs = env.call_method(ctx, "getExternalFilesDirs", "(Ljava/lang/String;)[Ljava/io/File;", &[JValue::Object(&JObject::null())])?.l()?;
        let dirs = jni::objects::JObjectArray::from(dirs);
        for i in 0..env.get_array_length(&dirs)? {
            // (A storage that is mounted but not readable just now is null.)
            let f = env.get_object_array_element(&dirs, i)?;
            if let Some(root) = path(env, &f)?.as_deref().and_then(storage_of)
                && !out.contains(&root)
            {
                out.push(root);
            }
        }
        for v in volumes {
            if !out.contains(&v) {
                out.push(v);
            }
        }
        let music = env.get_static_field("android/os/Environment", "DIRECTORY_MUSIC", "Ljava/lang/String;")?.l()?;
        let own = env.call_method(ctx, "getExternalFilesDir", "(Ljava/lang/String;)Ljava/io/File;", &[JValue::Object(&music)])?.l()?;
        if let Some(own) = path(env, &own)? {
            out.push(own);
        }
        Ok(out)
    })
    .unwrap_or_default()
}

/// Android 11 and later: the roots of the volumes mounted just now (internal storage, cards, USB
/// drives), from `StorageManager.getStorageVolumes`. Empty before 11, where `getDirectory` isn't
/// there and a USB drive can't be read by path anyway.
fn mounted_volumes(env: &mut JNIEnv, ctx: &JObject) -> jni::errors::Result<Vec<String>> {
    let sdk = env.get_static_field("android/os/Build$VERSION", "SDK_INT", "I")?.i()?;
    if sdk < 30 {
        return Ok(Vec::new());
    }
    let name = env.new_string("storage")?;
    let sm = env.call_method(ctx, "getSystemService", "(Ljava/lang/String;)Ljava/lang/Object;", &[JValue::Object(&name)])?.l()?;
    if sm.is_null() {
        return Ok(Vec::new());
    }
    let list = env.call_method(&sm, "getStorageVolumes", "()Ljava/util/List;", &[])?.l()?;
    let mut out = Vec::new();
    for i in 0..env.call_method(&list, "size", "()I", &[])?.i()? {
        let v = env.call_method(&list, "get", "(I)Ljava/lang/Object;", &[JValue::Int(i)])?.l()?;
        let state = env.call_method(&v, "getState", "()Ljava/lang/String;", &[])?.l()?;
        let state: String = env.get_string(&state.into())?.into();
        // Environment.MEDIA_MOUNTED, MEDIA_MOUNTED_READ_ONLY.
        if state != "mounted" && state != "mounted_ro" {
            continue;
        }
        let dir = env.call_method(&v, "getDirectory", "()Ljava/io/File;", &[])?.l()?;
        if dir.is_null() {
            continue;
        }
        let p = env.call_method(&dir, "getAbsolutePath", "()Ljava/lang/String;", &[])?.l()?;
        let p: String = env.get_string(&p.into())?.into();
        // Only what the library can take as a storage ("/storage/…"; not "/mnt/media_rw/…").
        if p.starts_with("/storage/") && !out.contains(&p) {
            out.push(p);
        }
    }
    Ok(out)
}

/// The root of the storage an app folder on it is in: "/storage/1234-ABCD/Android/data/x/files"
/// → "/storage/1234-ABCD".
fn storage_of(app_dir: &str) -> Option<String> {
    let cut = app_dir.find("/Android/")?;
    (cut > 0).then(|| app_dir[..cut].to_string())
}

/// Whether the app reads every file of shared storage by path, not only the ones Android takes
/// for audio and images (which leave out CUE sheets, SACD images and, before Android 17, DSD):
/// "All files access" on 11 and later; the storage permission on 9, and on 10 under
/// requestLegacyExternalStorage (AllFilesAccess.kt `readsAll`, the same rule).
pub fn sees_all_files() -> bool {
    with_env(|env, ctx| {
        let sdk = env.get_static_field("android/os/Build$VERSION", "SDK_INT", "I")?.i()?;
        if sdk >= 30 {
            return env.call_static_method("android/os/Environment", "isExternalStorageManager", "()Z", &[])?.z();
        }
        if sdk == 29 && !env.call_static_method("android/os/Environment", "isExternalStorageLegacy", "()Z", &[])?.z()? {
            return Ok(false);
        }
        let read = env.new_string("android.permission.READ_EXTERNAL_STORAGE")?;
        // PackageManager.PERMISSION_GRANTED
        Ok(env.call_method(ctx, "checkSelfPermission", "(Ljava/lang/String;)I", &[JValue::Object(&read)])?.i()? == 0)
    })
    .unwrap_or(false)
}

/// The root of internal storage ("/storage/emulated/0"), which the folder picker calls
/// `primary`.
pub fn storage_root() -> Option<String> {
    with_env(|env, _| {
        let dir = env.call_static_method("android/os/Environment", "getExternalStorageDirectory", "()Ljava/io/File;", &[])?.l()?;
        let p = env.call_method(&dir, "getAbsolutePath", "()Ljava/lang/String;", &[])?.l()?;
        Ok(env.get_string(&p.into())?.into())
    })
}

/// One of our Kotlin classes, through the app's class loader (a native thread's default one
/// can't see app classes).
pub(crate) fn app_class<'a>(env: &mut JNIEnv<'a>, ctx: &JObject, name: &str) -> jni::errors::Result<JClass<'a>> {
    let loader = env.call_method(ctx, "getClassLoader", "()Ljava/lang/ClassLoader;", &[])?.l()?;
    let name = env.new_string(name)?;
    let class = env.call_method(&loader, "loadClass", "(Ljava/lang/String;)Ljava/lang/Class;", &[JValue::Object(&name)])?.l()?;
    Ok(JClass::from(class))
}

fn strings(env: &mut JNIEnv, array: JObject) -> jni::errors::Result<Vec<String>> {
    let array = jni::objects::JObjectArray::from(array);
    let mut out = Vec::new();
    for i in 0..env.get_array_length(&array)? {
        let s = JString::from(env.get_object_array_element(&array, i)?);
        out.push(env.get_string(&s)?.into());
        env.delete_local_ref(s)?;
    }
    Ok(out)
}

/// The folders the user gave the app through the folder picker (HiddenSheets.kt), as paths:
/// the ones whose CUE sheets can be read.
pub fn granted_folders() -> Vec<String> {
    with_env(|env, ctx| {
        let class = app_class(env, ctx, "dev.local.hifi.HiddenSheets")?;
        let array = env.call_static_method(class, "granted", "(Landroid/content/Context;)[Ljava/lang/String;", &[JValue::Object(ctx)])?.l()?;
        strings(env, array)
    })
    .unwrap_or_default()
}

/// Copy the CUE sheets Android hides in `dirs` to `into` + each sheet's path (HiddenSheets.kt).
/// Returns the folders that were looked at. Blocks for a few milliseconds a folder.
pub fn copy_hidden_sheets(dirs: &[String], into: &str) -> Vec<String> {
    if dirs.is_empty() {
        return Vec::new();
    }
    with_env(|env, ctx| {
        let class = app_class(env, ctx, "dev.local.hifi.HiddenSheets")?;
        let array = env.new_object_array(dirs.len() as i32, "java/lang/String", JObject::null())?;
        for (i, d) in dirs.iter().enumerate() {
            let s = env.new_string(d)?;
            env.set_object_array_element(&array, i as i32, &s)?;
            env.delete_local_ref(s)?;
        }
        let into = env.new_string(into)?;
        let looked = env
            .call_static_method(
                class,
                "copy",
                "(Landroid/content/Context;[Ljava/lang/String;Ljava/lang/String;)[Ljava/lang/String;",
                &[JValue::Object(ctx), JValue::Object(&array), JValue::Object(&into)],
            )?
            .l()?;
        strings(env, looked)
    })
    .unwrap_or_default()
}

/// Whoever waits for the folder picker's answer.
static PICKING: Mutex<Option<std::sync::mpsc::Sender<Option<String>>>> = Mutex::new(None);

/// Show Android's folder picker and wait for the answer: the chosen folder as a `content://`
/// tree URI (see `folders::tree_uri_path`), or None when the user closed it. Blocks: call it
/// off the UI thread.
/// `start`: a folder to open the picker at (None: wherever it opens by itself).
pub fn pick_folder(start: Option<&str>) -> Option<String> {
    let (tx, rx) = std::sync::mpsc::channel();
    // A picker still open from an earlier call answers nobody: its waiter gets None.
    *PICKING.lock().unwrap() = Some(tx);
    let shown = with_env(|env, ctx| {
        let class = app_class(env, ctx, "dev.local.hifi.MainActivity")?;
        let start: JObject = match start {
            Some(s) => env.new_string(s)?.into(),
            None => JObject::null(),
        };
        env.call_static_method(class, "pickFolder", "(Ljava/lang/String;)Z", &[JValue::Object(&start)])?.z()
    })
    .unwrap_or(false);
    if !shown {
        PICKING.lock().unwrap().take();
        return None;
    }
    rx.recv().ok().flatten()
}

/// The folder picker closed: `uri` is the chosen folder, null when there is none.
#[unsafe(no_mangle)]
pub extern "system" fn Java_dev_local_hifi_MainActivity_nativeFolderPicked(mut env: JNIEnv, _class: JClass, uri: JString) {
    let uri: Option<String> = if uri.is_null() { None } else { env.get_string(&uri).ok().map(Into::into) };
    if let Some(tx) = PICKING.lock().unwrap().take() {
        let _ = tx.send(uri);
    }
}

struct Published {
    rev: u64,
    paused: bool,
    network: bool,
    position: f64,
    at: Instant,
}

static PUBLISHED: Mutex<Option<Published>> = Mutex::new(None);

/// A new track started: show it in the media notification (starting the service if needed).
pub fn set_track(_app: &AppHandle, rev: u64, t: TrackInfo) {
    with_env(|env, ctx| {
        let class = service_class(env, ctx)?;
        let title = env.new_string(&t.title)?;
        let artist: JObject = match &t.artist {
            Some(a) => env.new_string(a)?.into(),
            None => JObject::null(),
        };
        let album: JObject = match &t.album {
            Some(a) => env.new_string(a)?.into(),
            None => JObject::null(),
        };
        let cover: JObject = match &t.cover {
            Some(b) => env.byte_array_from_slice(b)?.into(),
            None => JObject::null(),
        };
        env.call_static_method(
            &class,
            "update",
            "(Landroid/content/Context;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;J[B)V",
            &[
                JValue::Object(ctx),
                JValue::Object(&title),
                JValue::Object(&artist),
                JValue::Object(&album),
                JValue::Long((t.duration * 1000.0) as i64),
                JValue::Object(&cover),
            ],
        )?;
        Ok(())
    });
    *PUBLISHED.lock().unwrap() = Some(Published { rev, paused: t.paused, network: t.network, position: 0.0, at: Instant::now() });
    progress(0.0, !t.paused, t.network);
}

/// Music is about to start on an output of this phone: whether it may (see `mayPlay` in
/// PlaybackService.kt). False during a call: it is to stay paused, and Android's audio focus
/// starts it after the call.
pub fn may_play() -> bool {
    with_env(|env, ctx| {
        let class = service_class(env, ctx)?;
        env.call_static_method(&class, "mayPlay", "(Landroid/content/Context;)Z", &[JValue::Object(ctx)])?.z()
    })
    .unwrap_or(true)
}

/// The sleep timer has ended the music (`fellAsleep` in PlaybackService.kt): no call's end starts
/// it again, whether the call paused it before or comes before the pause is reported.
pub fn fell_asleep() {
    with_env(|env, ctx| {
        let class = service_class(env, ctx)?;
        env.call_static_method(&class, "fellAsleep", "()V", &[])?;
        Ok(())
    });
}

/// The cover for the track `set_track` gave without one, found since (the album's): added to
/// what the notification shows, nothing else about it touched. Call in turn with `set_track`
/// (the service applies both in the order they came).
pub fn set_cover(_app: &AppHandle, rev: u64, cover: Vec<u8>) {
    if !PUBLISHED.lock().unwrap().as_ref().is_some_and(|p| p.rev == rev) {
        return;
    }
    with_env(|env, ctx| {
        let class = service_class(env, ctx)?;
        let cover = env.byte_array_from_slice(&cover)?;
        env.call_static_method(&class, "cover", "(Landroid/content/Context;[B)V", &[JValue::Object(ctx), JValue::Object(&cover)])?;
        Ok(())
    });
}

fn progress(position: f64, playing: bool, network: bool) {
    with_env(|env, ctx| {
        let class = service_class(env, ctx)?;
        env.call_static_method(
            &class,
            "progress",
            "(Landroid/content/Context;JZZ)V",
            &[JValue::Object(ctx), JValue::Long((position * 1000.0) as i64), JValue::Bool(playing.into()), JValue::Bool(network.into())],
        )?;
        Ok(())
    });
}

/// Nothing is loaded any more: drop the notification and the foreground service.
pub fn clear(_app: &AppHandle) {
    *PUBLISHED.lock().unwrap() = None;
    with_env(|env, ctx| {
        let class = service_class(env, ctx)?;
        env.call_static_method(&class, "clear", "(Landroid/content/Context;)V", &[JValue::Object(ctx)])?;
        Ok(())
    });
}

/// Called from the queue thread every tick: resend position and state when the user paused,
/// resumed or seeked (Android runs the clock on from the last update by itself).
pub fn sync(_app: &AppHandle, rev: u64, position: f64, paused: bool) {
    let push = {
        let mut g = PUBLISHED.lock().unwrap();
        match g.as_mut() {
            Some(p) if p.rev == rev => {
                let expected = if p.paused { p.position } else { p.position + p.at.elapsed().as_secs_f64() };
                if p.paused != paused || (position - expected).abs() > 1.0 {
                    p.paused = paused;
                    p.position = position;
                    p.at = Instant::now();
                    Some(p.network)
                } else {
                    None
                }
            }
            _ => None,
        }
    };
    if let Some(network) = push {
        progress(position, !paused, network);
    }
}

/// The player is gone without a word to the session (the queue's next track didn't open):
/// what was shown as playing has stopped where it was.
pub fn stopped(rev: u64) {
    let (position, network) = {
        let mut g = PUBLISHED.lock().unwrap();
        let Some(p) = g.as_mut().filter(|p| p.rev == rev && !p.paused) else { return };
        p.position += p.at.elapsed().as_secs_f64();
        p.paused = true;
        p.at = Instant::now();
        (p.position, p.network)
    };
    progress(position, false, network);
}

pub fn install(_app: &AppHandle) {}

/// Play, pause and a call's pause one after another, in the order they were asked: a call that
/// ends at once mustn't have its Play overtaken by its pause, with nothing to start the music
/// again.
fn in_turn(app: AppHandle, cmd: jint) {
    static TURNS: OnceLock<mpsc::Sender<(AppHandle, jint, u64)>> = OnceLock::new();
    let turns = TURNS.get_or_init(|| {
        let (tx, rx) = mpsc::channel::<(AppHandle, jint, u64)>();
        std::thread::spawn(move || {
            for (app, cmd, slept) in rx {
                play_or_pause(&app, cmd, slept);
            }
        });
        tx
    });
    let state = app.state::<AppState>();
    match cmd {
        0 => _ = crate::key_pressed(&state, None),
        1 | 2 => _ = crate::key_pressed(&state, Some(cmd == 1)),
        _ => {}
    }
    let slept = state.slept.load(Ordering::Acquire);
    let _ = turns.send((app, cmd, slept));
}

/// Commands 0, 1, 2, 7 and 8 of `nativeCommand`. `slept`: the sleep timer's count when it was
/// asked: what waited its turn past the timer's end starts nothing any more.
fn play_or_pause(app: &AppHandle, cmd: jint, slept: u64) {
    let state = app.state::<AppState>();
    if cmd == 7 {
        return crate::yield_output(&state, |_| {});
    }
    let playing = state.player.lock().unwrap().as_ref().filter(|p| !p.is_finished()).map(|p| !p.is_paused() && p.output_error().is_none());
    if let Some(playing) = playing {
        // Play after the DAC went away starts the track anew there (see `set_playing`).
        crate::set_playing_unless_asleep(&state, matches!(cmd, 1 | 8) || (cmd == 0 && !playing), slept);
    } else if cmd < 2 && state.slept.load(Ordering::Acquire) == slept {
        // A finished track needs to start again, even after the engine has released it.
        crate::remote_command(app, "resume");
    }
}

/// Buttons in the media notification, on the lock screen, on headphones.
/// 0 toggle, 1 play, 2 pause, 3 next, 4 previous (restarts the track past 3 s), 5 seek to
/// `arg` seconds, 6 the previous queue entry (a long press of the volume down key), 7 a call or
/// another app is to be heard: pause and let the output go (see [`crate::yield_output`]), 8 it is
/// over: what was paused for it plays on (nothing else starts, where that is gone).
#[unsafe(no_mangle)]
pub extern "system" fn Java_dev_local_hifi_PlaybackService_nativeCommand(_env: JNIEnv, _class: JClass, cmd: jint, arg: jdouble) {
    let Some(app) = crate::APP.get() else { return };
    let app = app.clone();
    if matches!(cmd, 0..=2 | 7 | 8) {
        return in_turn(app, cmd);
    }
    // Track changes open files: never on the UI thread that called us.
    std::thread::spawn(move || {
        let state = app.state::<AppState>();
        match cmd {
            3 => crate::jump(&state, 1, state.slept.load(Ordering::Acquire)),
            4 => crate::jump(&state, -1, state.slept.load(Ordering::Acquire)),
            // A long press of the volume down key: the previous entry, not the button's restart.
            6 => crate::previous_entry(&state),
            5 => {
                crate::seek_to(&state, arg);
            }
            _ => {}
        }
    });
}

/// The user granted access to the shared Music folder: scan it now.
#[unsafe(no_mangle)]
pub extern "system" fn Java_dev_local_hifi_MainActivity_nativeStorageGranted(_env: JNIEnv, _class: JClass) {
    if let Some(app) = crate::APP.get() {
        app.state::<crate::library::Library>().access_changed(app.clone());
    }
}
