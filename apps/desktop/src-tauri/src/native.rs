//! The door for a native UI (Jetpack Compose on Android, SwiftUI on Apple platforms, WinUI 3 on
//! Windows): the build of this crate without Tauri (`crates/app-native`, cfg `native_shell`)
//! starts here.
//!
//! The UI calls the very commands the web UI calls through Tauri, by the same names, with the
//! same JSON arguments and answers (`apps/desktop/src/lib/api.ts` describes them), and gets the
//! same events. Nothing here knows any command: the list is `with_commands!` in lib.rs, which
//! the Tauri app hands to Tauri.
//!
//! - [`start`] once, at launch: the start-up the Tauri app does (`start_up` in lib.rs).
//!   On Apple platforms and Windows call it on the main (UI) thread, as Tauri's setup runs (the
//!   system media controls hook up there). On Windows call [`set_window`] first: the system
//!   media controls belong to a window, and Tauri's is not there to ask.
//! - [`invoke`] for every call, from any thread but the UI's own: it blocks until the command
//!   is done, and some take seconds (a device switching rates, a sign-in page left open). A
//!   command that panics ends the process, as a crash of the Tauri app would (see [`invoke`]).
//! - `on_event(name, payload)` for every event, on whatever thread sends it: `player`,
//!   `library`, `marks`, `remote`, and here also `streaming-login` (below) and, on the Mac,
//!   Windows, Linux (the web page there) and the iPhone, `outputs` `{ arrived }`: the system's
//!   outputs changed; `arrived`: the uids of those just plugged in or switched on (none when some
//!   only went, or are back after a moment). On the iPhone: its one route is another one now,
//!   loaded music or not; `arrived`: that one, if something was connected (none when something
//!   went, or was picked by hand). What plays moves to it, or pauses, by itself
//!   (`ios_session.rs`): the event is for what is shown.
//! - [`shutdown`] when the process ends: lets go of the DAC.
//!
//! Five commands exist only here, for what the web view did itself or the native UI alone offers:
//! - `cover_path { id, small }`: the file the `cover://localhost/<id>[/small]` address serves
//!   in the Tauri app (the grid's small copy made if it isn't yet), or null.
//! - `streaming_login_result { url }`: a streaming sign-in shows the service's page in a web
//!   view of the UI's own. The `streaming-login` event says `{ url, redirect }`: open `url`, and
//!   when the page goes to an address starting with `redirect`, hand that address back here;
//!   `url: null` when the user closed the page. `streaming_login` (still waiting on its own
//!   thread) then finishes and answers; close the page when it does, whichever way it ended
//!   (Qobuz's redirect may reach us without the page, and a sign-in gives up after 15 minutes).
//! - `usb_ask_again { uid }` (Android): forget that our USB driver was refused output `uid` (every
//!   USB DAC for null), so the next playback there asks for access again instead of playing
//!   through Android until the DAC is replugged. The UI then restarts what plays, if anything.
//! - `usb_not_allowed { usbId }` (Android): with nothing playing the UI has Android ask for
//!   access itself; it wasn't given, so the next playback on that USB device goes through
//!   Android unasked.
//! - `output_log` (Android): the app and device, then the logger's last lines, as one text for
//!   a tester to send us (no adb needed). Elsewhere a line saying there is none.
//! - `set_native_rate { mode }` (Android): "off", "auto" or "always" (anything else is auto),
//!   whether a track plays at its own rate through Android's own outputs (speaker, wired, line
//!   out; see `hifi_engine::native_rate`). Send it at start and on every change; the next
//!   playback goes by it, so the UI restarts what plays. Elsewhere it does nothing.

use std::panic::AssertUnwindSafe;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock, mpsc};
use std::time::Duration;

use serde_json::Value;
use tauri::{AppHandle, Emitter, Manager, PackageInfo, PathResolver, State};

// The command list names the commands as lib.rs sees them (`list_devices`, `eq::eq_state`).
use super::*;

/// Where the app keeps its files, and its version: what Tauri works out by itself.
pub struct Config {
    /// Settings, the library index, playlists, crash reports (Tauri's `app_data_dir`).
    pub data_dir: PathBuf,
    /// Covers and other copies that can be made again (`app_cache_dir`).
    pub cache_dir: PathBuf,
    /// Data that stays on this device (`app_local_data_dir`; Android: copied CUE sheets).
    pub local_data_dir: PathBuf,
    /// The user's documents (iPhone: the folder Files shows; favourites are mirrored there).
    pub document_dir: Option<PathBuf>,
    /// Where a computer saves exported playlists.
    pub download_dir: Option<PathBuf>,
    /// The app's version ("0.26.1"), as the UI and crash reports show it.
    pub version: String,
}

static CORE: OnceLock<AppHandle> = OnceLock::new();

/// The command list (lib.rs) and the commands only a native UI has, for macro `$m`.
macro_rules! native_commands {
    ($($m:tt)*) => {
        crate::with_commands!([$($m)*] cover_path, streaming_login_result, usb_ask_again, usb_not_allowed, output_log, set_native_rate)
    };
}

/// An error as the UI gets one: `{"code":"other","message":...}`.
fn other(message: impl std::fmt::Display) -> String {
    serde_json::to_string(&UserError::other(message)).unwrap_or_default()
}

/// Start the core: once per process (a second call is an error, nothing else happens).
pub fn start(config: Config, on_event: Box<dyn Fn(&str, &str) + Send + Sync>) -> Result<(), String> {
    static STARTED: AtomicBool = AtomicBool::new(false);
    if STARTED.swap(true, Ordering::SeqCst) {
        return Err(other("the core has started already"));
    }
    let paths = PathResolver {
        app_data_dir: config.data_dir,
        app_cache_dir: config.cache_dir,
        app_local_data_dir: config.local_data_dir,
        document_dir: config.document_dir,
        download_dir: config.download_dir,
    };
    let app = AppHandle::new(PackageInfo { name: "BitSpring".into(), version: config.version }, paths, on_event);
    app.manage(AppState::default());
    start_up(&app).map_err(other)?;
    // Windows: the website build clears old update downloads, which takes the version.
    #[cfg(all(windows, feature = "updater"))]
    update::started(&app.package_info().version);
    let _ = CORE.set(app);
    Ok(())
}

/// Windows: the native UI's main window, for the system media controls (SMTC: the media keys,
/// the volume flyout's player), which Windows binds to a window. Call it before [`start`], which
/// hooks them up; only the first call counts. Without it, or with null, there are no system media
/// controls and nothing else changes (the tests run that way).
///
/// # Safety
/// `hwnd` is null or the handle of the app's main top-level window, made on the thread that then
/// calls [`start`], and alive for as long as the core runs (the process, for a main window).
#[cfg(windows)]
pub unsafe fn set_window(hwnd: *mut std::ffi::c_void) {
    // SAFETY: as this function's caller promises.
    unsafe { windows_media::set_window(hwnd) }
}

/// Windows: whether this is the native app's website build, the one that updates itself
/// (`update_check` says `enabled` only then, and only in a release build). The Microsoft Store's
/// is built without the updater (`--no-default-features`), and a development build updates
/// nothing. Call it before [`start`]; the default is no.
#[cfg(windows)]
pub fn set_update_channel(website: bool) {
    #[cfg(feature = "updater")]
    update::set_website(website);
    #[cfg(not(feature = "updater"))]
    let _ = website;
}

/// Run `command` with `args_json` (a JSON object, as `invoke` takes it in api.ts; empty for
/// none). `Ok`: the answer as JSON. `Err`: the error as JSON, as the web UI would get it (a
/// `UserError` is `{code, ...}`); an unknown command or arguments that don't fit give
/// `{"code":"other","message":...}`.
///
/// A command that panics doesn't answer: the process ends (`abort`), as the Tauri app does when
/// a command breaks. Carrying on isn't safe: a lock the command held stays poisoned, so every
/// later command would fail and the threads that take it (the queue's, the player's) would die
/// at their next lock, without a word. The crash hook (crash.rs) has written the report by then,
/// and the app shows it at the next start. The panic is still caught first, so it never unwinds
/// into the caller (JNI, Swift), which would be undefined behaviour.
pub fn invoke(command: &str, args_json: &str) -> Result<String, String> {
    let app = CORE.get().ok_or_else(|| other("the core hasn't started"))?;
    let args: Value = match args_json.trim() {
        "" => Value::Null,
        json => serde_json::from_str(json).map_err(|e| other(format!("the arguments of {command} aren't JSON: {e}")))?,
    };
    let handler = native_commands!(tauri::generate_handler);
    // Caught so it can't unwind into the caller; then the end, as above.
    match std::panic::catch_unwind(AssertUnwindSafe(|| handler(app, command, args))) {
        Ok(Some(Ok(answer))) => Ok(answer.to_string()),
        Ok(Some(Err(error))) => Err(error.to_string()),
        Ok(None) => Err(other(format!("no such command: {command}"))),
        Err(_) => {
            let line = format!("{command} panicked: the core can't go on safely, ending the process (crash.txt has the panic)");
            // (Logcat on Android; elsewhere the console the app was started from.)
            #[cfg(target_os = "android")]
            log::error!("{line}");
            #[cfg(not(target_os = "android"))]
            eprintln!("{line}");
            std::process::abort()
        }
    }
}

/// The names of every command [`invoke`] knows.
pub fn commands() -> &'static [&'static str] {
    native_commands!(tauri::command_names)
}

/// The process is ending: what the Tauri app does on exit (the DAC goes back to the system).
/// Windows: then an update installed with `update_install` starts its installer, which waits for
/// the app to be gone (the UI quits next).
pub fn shutdown() {
    if let Some(app) = CORE.get() {
        shut_down(app);
    }
    #[cfg(all(windows, feature = "updater"))]
    update::launch_staged();
}

/// The file the `cover://localhost/<id>[/small]` address serves in the Tauri app, if any.
#[tauri::command(async)]
fn cover_path(app: AppHandle, lib: State<'_, library::Library>, id: String, small: bool) -> Option<String> {
    let file = lib.cover_file(&app, &id, small)?;
    Some(std::path::absolute(&file).unwrap_or(file).to_string_lossy().into_owned())
}

/// The sign-in waiting for its page (see `sign_in_page`), with its number.
static LOGIN: Mutex<Option<(u64, mpsc::Sender<Option<String>>)>> = Mutex::new(None);

/// Show a streaming service's sign-in page `url` in the UI and wait until it is sent to an
/// address starting with `redirect` (that address) or closed (None). `tx` and `rx` are the
/// sign-in's channel: Qobuz's loopback server may answer on it too.
#[cfg_attr(not(all(feature = "streaming", not(target_os = "ios"))), allow(dead_code))]
pub(crate) fn sign_in_page(app: &AppHandle, url: &str, redirect: &str, tx: mpsc::Sender<Option<String>>, rx: mpsc::Receiver<Option<String>>) -> Option<String> {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let mine = NEXT.fetch_add(1, Ordering::Relaxed);
    // A page still open from an earlier sign-in answers nobody any more.
    *LOGIN.lock().unwrap() = Some((mine, tx));
    let _ = app.emit("streaming-login", serde_json::json!({ "url": url, "redirect": redirect }));
    let got = rx.recv_timeout(Duration::from_secs(15 * 60)).ok().flatten();
    let mut waiting = LOGIN.lock().unwrap();
    if waiting.as_ref().is_some_and(|(n, _)| *n == mine) {
        waiting.take();
    }
    got
}

/// Where the sign-in page went (an address starting with the `redirect` of the
/// `streaming-login` event), or None: the user closed it.
#[tauri::command]
fn streaming_login_result(url: Option<String>) {
    if let Some((_, tx)) = LOGIN.lock().unwrap().take() {
        let _ = tx.send(url);
    }
}

/// Android: our USB driver may ask for output `uid`'s DAC again (all of them for None).
#[tauri::command]
fn usb_ask_again(uid: Option<String>) {
    #[cfg(target_os = "android")]
    hifi_engine::android_out::forget_refusal(uid.as_deref());
    #[cfg(not(target_os = "android"))]
    let _ = uid;
}

/// Android: the user was asked for USB device `usb_id` outside a playback, and didn't allow it.
#[tauri::command]
fn usb_not_allowed(usb_id: i32) {
    #[cfg(target_os = "android")]
    hifi_engine::android_out::note_denied(usb_id);
    #[cfg(not(target_os = "android"))]
    let _ = usb_id;
}

/// Android: the native-rate mode for Android's own outputs (`android_out::set_native_rate`).
#[tauri::command]
fn set_native_rate(mode: String) {
    #[cfg(target_os = "android")]
    hifi_engine::android_out::set_native_rate(&mode);
    #[cfg(not(target_os = "android"))]
    let _ = mode;
}

/// Android: the output log (`android_media::output_log`). Elsewhere nothing keeps one.
#[tauri::command]
fn output_log(app: AppHandle) -> String {
    #[cfg(target_os = "android")]
    return crate::android_media::output_log(&app.package_info().version);
    #[cfg(not(target_os = "android"))]
    {
        let _ = app;
        "The output log is kept on Android only.".into()
    }
}
