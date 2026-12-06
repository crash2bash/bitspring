//! The DLL's four C functions, called as C# calls them: C strings in, pointers out, every answer
//! given back to `bitspring_free`. What the commands answer is crates/app-native/tests/door.rs's
//! business; here it is the door: its errors, its strings, its events.
//!
//! The core starts once per process, so the tests share one start (`core()`, temporary folders,
//! no window) and none depends on another's order: a start that is meant to fail fails in the
//! door, before it reaches the core, so it never uses up the start `core()` needs. Nothing here
//! plays: no command that opens an audio output is called (the machine running the tests may be
//! someone's listening room).
#![cfg(windows)]

use std::ffi::{CStr, CString, c_char, c_void};
use std::path::{Path, PathBuf};
use std::ptr;
use std::sync::{Condvar, Mutex, OnceLock};
use std::time::{Duration, Instant};

use bitspring_windows::{bitspring_free, bitspring_invoke, bitspring_shutdown, bitspring_start};
use serde_json::{Value, json};

/// Every event the callback got: name, payload, and the context it came with (as an address).
static EVENTS: Mutex<Vec<(String, String, usize)>> = Mutex::new(Vec::new());
static EVENT_CAME: Condvar = Condvar::new();

/// What `context` points to: never read, only compared.
static CONTEXT: u8 = 0;

fn context() -> *mut c_void {
    ptr::addr_of!(CONTEXT) as *mut c_void
}

/// The callback, as C#'s `[UnmanagedCallersOnly]` one: copy and return.
unsafe extern "C" fn on_event(name: *const c_char, payload_json: *const c_char, context: *mut c_void) {
    // SAFETY: the core passes NUL-terminated strings, valid for the call.
    let (name, payload) = unsafe { (CStr::from_ptr(name), CStr::from_ptr(payload_json)) };
    let event = (name.to_string_lossy().into_owned(), payload.to_string_lossy().into_owned(), context as usize);
    EVENTS.lock().unwrap().push(event);
    EVENT_CAME.notify_all();
}

struct Core {
    /// A folder holding one album: a short WAV.
    music: PathBuf,
    /// The folders `core()` started with, as C strings, for a second start.
    data: CString,
}

fn c(s: &str) -> CString {
    CString::new(s).unwrap()
}

fn path_c(p: &Path) -> CString {
    c(p.to_str().expect("a temporary folder with a UTF-8 name"))
}

/// The string the door returned, as JSON, given back to `bitspring_free`.
fn take(s: *mut c_char) -> Value {
    assert!(!s.is_null());
    // SAFETY: a string the door returned, not yet freed.
    let text = unsafe { CStr::from_ptr(s) }.to_str().expect("UTF-8").to_owned();
    // SAFETY: as above; freed once.
    unsafe { bitspring_free(s) };
    serde_json::from_str(&text).unwrap_or_else(|e| panic!("not JSON ({e}): {text}"))
}

/// `bitspring_start` with these folders and no window: None when it started, else the error.
fn start(data: Option<&CStr>, cache: Option<&CStr>, local: Option<&CStr>, version: Option<&CStr>) -> Option<Value> {
    let p = |s: Option<&CStr>| s.map_or(ptr::null(), CStr::as_ptr);
    // SAFETY: NULL or C strings that outlive the call; the callback and the context live forever.
    let answer = unsafe {
        bitspring_start(p(data), p(cache), p(local), ptr::null(), ptr::null(), p(version), ptr::null(), ptr::null_mut(), Some(on_event), context())
    };
    (!answer.is_null()).then(|| take(answer))
}

fn core() -> &'static Core {
    static CORE: OnceLock<Core> = OnceLock::new();
    CORE.get_or_init(|| {
        let root = tempfile::tempdir().unwrap().keep();
        let dir = |name: &str| {
            let d = root.join(name);
            std::fs::create_dir_all(&d).unwrap();
            d
        };
        let music = dir("music");
        let album = music.join("Test Artist - Test Album");
        std::fs::create_dir_all(&album).unwrap();
        write_wav(&album.join("01 - Tone.wav"));
        let (data, cache, local) = (path_c(&dir("data")), path_c(&dir("cache")), path_c(&dir("local")));
        let documents = path_c(&dir("documents"));
        let version = c("9.8.7");
        // SAFETY: C strings that outlive the call; no window; the callback and the context live
        // forever.
        let answer = unsafe {
            bitspring_start(
                data.as_ptr(),
                cache.as_ptr(),
                local.as_ptr(),
                documents.as_ptr(),
                ptr::null(),
                version.as_ptr(),
                ptr::null(),
                ptr::null_mut(),
                Some(on_event),
                context(),
            )
        };
        assert!(answer.is_null(), "the core starts: {}", take(answer));
        Core { music, data }
    })
}

/// Half a second of a 440 Hz tone, 44.1 kHz, 16 bits, stereo.
fn write_wav(path: &Path) {
    let (rate, channels, frames) = (44_100u32, 2u16, 22_050u32);
    let data_len = frames * u32::from(channels) * 2;
    let mut out = Vec::new();
    out.extend_from_slice(b"RIFF");
    out.extend_from_slice(&(36 + data_len).to_le_bytes());
    out.extend_from_slice(b"WAVEfmt ");
    out.extend_from_slice(&16u32.to_le_bytes());
    out.extend_from_slice(&1u16.to_le_bytes()); // PCM
    out.extend_from_slice(&channels.to_le_bytes());
    out.extend_from_slice(&rate.to_le_bytes());
    out.extend_from_slice(&(rate * u32::from(channels) * 2).to_le_bytes());
    out.extend_from_slice(&(channels * 2).to_le_bytes());
    out.extend_from_slice(&16u16.to_le_bytes());
    out.extend_from_slice(b"data");
    out.extend_from_slice(&data_len.to_le_bytes());
    for i in 0..frames {
        let v = ((i as f64 * 440.0 * std::f64::consts::TAU / f64::from(rate)).sin() * 8000.0) as i16;
        for _ in 0..channels {
            out.extend_from_slice(&v.to_le_bytes());
        }
    }
    std::fs::write(path, out).unwrap();
}

/// `bitspring_invoke` with raw pointers: the answer as JSON, and what `ok` said.
fn invoke_raw(command: *const c_char, args: *const c_char) -> (Value, bool) {
    core();
    // Neither true nor false, so a door that forgot to write it is caught.
    let mut ok: u8 = 2;
    // SAFETY: NULL or C strings that outlive the call; `ok` is a writable byte, a C bool's size.
    let answer = unsafe { bitspring_invoke(command, args, (&raw mut ok).cast::<bool>()) };
    assert!(ok <= 1, "ok was left unset");
    (take(answer), ok == 1)
}

fn invoke(command: &str, args: Value) -> (Value, bool) {
    let (command, args) = (c(command), c(&args.to_string()));
    invoke_raw(command.as_ptr(), args.as_ptr())
}

fn ok(command: &str, args: Value) -> Value {
    let (answer, ok) = invoke(command, args);
    assert!(ok, "{command} failed: {answer}");
    answer
}

/// An `other` error, as the door and the command layer make them.
fn is_other(e: &Value, says: &str) {
    assert_eq!(e["code"], "other", "{e}");
    assert!(e["message"].as_str().is_some_and(|m| m.contains(says)), "not about `{says}`: {e}");
}

#[test]
fn real_commands_answer_with_ok_and_json() {
    let locales = ok("system_locales", json!({}));
    assert!(locales.as_array().is_some_and(|l| l.iter().all(Value::is_string)), "{locales}");

    let report = ok("crash_report", json!({}));
    assert!(report.is_null() || report.is_string(), "{report}");

    let library = ok("library_status", json!({}));
    for key in ["folders", "albums", "tracks", "scanning", "revision"] {
        assert!(library.get(key).is_some(), "no `{key}` in {library}");
    }

    let update = ok("update_check", json!({}));
    assert_eq!(update["current"], "9.8.7", "the version given to bitspring_start");
}

#[test]
fn null_arguments_are_the_same_as_none() {
    let command = c("system_locales");
    let (with_null, ok_null) = invoke_raw(command.as_ptr(), ptr::null());
    let (with_empty, ok_empty) = invoke_raw(command.as_ptr(), c"".as_ptr());
    assert!(ok_null && ok_empty);
    assert_eq!(with_null, with_empty);
}

#[test]
fn a_null_ok_is_allowed() {
    core();
    let command = c("system_locales");
    // SAFETY: a C string that outlives the call; `ok` may be NULL.
    let answer = unsafe { bitspring_invoke(command.as_ptr(), ptr::null(), ptr::null_mut()) };
    assert!(take(answer).is_array());
}

#[test]
fn an_unknown_command_is_an_other_error() {
    let (e, ok) = invoke("no_such_command", json!({}));
    assert!(!ok);
    is_other(&e, "no_such_command");
}

#[test]
fn arguments_that_arent_json_are_an_error() {
    let (command, args) = (c("system_locales"), c("{not json"));
    let (e, ok) = invoke_raw(command.as_ptr(), args.as_ptr());
    assert!(!ok);
    is_other(&e, "aren't JSON");
}

#[test]
fn a_null_command_is_an_error() {
    let (e, ok) = invoke_raw(ptr::null(), ptr::null());
    assert!(!ok);
    is_other(&e, "the command is missing");
}

#[test]
fn a_command_that_isnt_utf8_is_an_error() {
    let command = CString::new(&b"status\xff\xfe"[..]).unwrap();
    let (e, ok) = invoke_raw(command.as_ptr(), ptr::null());
    assert!(!ok);
    is_other(&e, "the command isn't UTF-8");
}

#[test]
fn freeing_null_does_nothing() {
    // SAFETY: NULL is allowed.
    unsafe { bitspring_free(ptr::null_mut()) };
}

#[test]
fn a_second_start_is_an_error_and_changes_nothing() {
    let core = core();
    let e = start(Some(&core.data), Some(&core.data), Some(&core.data), Some(c"0.0.1")).expect("an error");
    is_other(&e, "started already");
    // The first start carries on, with its own version.
    assert_eq!(ok("update_check", json!({}))["current"], "9.8.7");
}

/// These fail in the door, before the core is reached: run before or after `core()`'s start,
/// they neither use it up nor count as a second start (the message says which check failed).
#[test]
fn a_required_argument_null_or_empty_is_an_error() {
    let (dir, version) = (c("C:\\nowhere"), c("1.0"));
    let (some, empty) = (Some(dir.as_c_str()), Some(c""));
    let v = Some(version.as_c_str());
    let cases = [
        ((None, some, some, v), "data_dir is missing"),
        ((empty, some, some, v), "data_dir is missing"),
        ((some, None, some, v), "cache_dir is missing"),
        ((some, empty, some, v), "cache_dir is missing"),
        ((some, some, None, v), "local_data_dir is missing"),
        ((some, some, empty, v), "local_data_dir is missing"),
        ((some, some, some, None), "version is missing"),
    ];
    for ((data, cache, local, version), says) in cases {
        let e = start(data, cache, local, version).unwrap_or_else(|| panic!("started without: {says}"));
        is_other(&e, says);
    }
    // A path that isn't UTF-8 is an error too, not a path.
    let bad = CString::new(&b"C:\\caf\xe9"[..]).unwrap();
    let e = start(Some(&bad), some, some, v).expect("an error");
    is_other(&e, "data_dir isn't UTF-8");
    // No callback either.
    // SAFETY: C strings that outlive the call.
    let answer = unsafe {
        bitspring_start(
            dir.as_ptr(),
            dir.as_ptr(),
            dir.as_ptr(),
            ptr::null(),
            ptr::null(),
            version.as_ptr(),
            ptr::null(),
            ptr::null_mut(),
            None,
            ptr::null_mut(),
        )
    };
    is_other(&take(answer), "on_event is missing");
    // Nor a channel the app doesn't have.
    let nonsense = c("nonsense");
    // SAFETY: C strings that outlive the call; the callback and the context live forever.
    let answer = unsafe {
        bitspring_start(
            dir.as_ptr(),
            dir.as_ptr(),
            dir.as_ptr(),
            ptr::null(),
            ptr::null(),
            version.as_ptr(),
            nonsense.as_ptr(),
            ptr::null_mut(),
            Some(on_event),
            context(),
        )
    };
    is_other(&take(answer), "no such channel: nonsense");
    // None of them used up the start (run alone, this test is the first to start the core here).
    core();
    ok("system_locales", json!({}));
}

/// Wait until `pred` holds for the events so far.
fn wait_for_event(pred: impl Fn(&(String, String, usize)) -> bool, within: Duration) -> bool {
    let deadline = Instant::now() + within;
    let mut events = EVENTS.lock().unwrap();
    loop {
        if events.iter().any(&pred) {
            return true;
        }
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return false;
        }
        events = EVENT_CAME.wait_timeout(events, left).unwrap().0;
    }
}

#[test]
fn events_reach_the_callback_with_their_context() {
    let core = core();
    let folder = core.music.to_str().unwrap().to_owned();
    let status = ok("library_add_folder", json!({ "path": folder }));
    assert!(status["folders"].as_array().unwrap().iter().any(|f| *f == folder.as_str()), "{status}");
    let ours = context() as usize;
    assert!(
        wait_for_event(|(name, payload, context)| name == "library" && payload == "null" && *context == ours, Duration::from_secs(10)),
        "a `library` event with the context given to bitspring_start: {:?}",
        EVENTS.lock().unwrap()
    );
    // Every event came with it.
    assert!(EVENTS.lock().unwrap().iter().all(|(_, _, context)| *context == ours));
}

#[test]
fn shutdown_can_be_called_and_the_core_still_answers() {
    core();
    bitspring_shutdown();
    ok("system_locales", json!({}));
}
