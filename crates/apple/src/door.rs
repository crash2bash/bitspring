//! The four C functions of include/bitspring.h, and the way back for events.
//!
//! Nothing here may unwind into Swift: every entry point runs its work under `catch_unwind` and
//! turns whatever went wrong into an error JSON (a Rust panic crossing a C frame aborts the
//! process). The command layer catches its own panics too; this is for the door's.
//!
//! Strings go both ways as NUL-terminated UTF-8. What Rust hands Swift (an answer, an error) is
//! Swift's until it gives it back to `bitspring_free`; what Swift hands Rust (arguments, and the
//! names and payloads of events going the other way) is only borrowed for the call.

use std::ffi::{CStr, CString, OsStr, c_char, c_void};
use std::os::unix::ffi::OsStrExt;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::PathBuf;
use std::ptr;

use bitspring_native::native;
use hifi_engine::UserError;

/// `bitspring_event_fn`: `(name, payload_json, context)`.
type EventFn = unsafe extern "C" fn(name: *const c_char, payload_json: *const c_char, context: *mut c_void);

/// An error as the UI gets every other one: `{"code":"other","message":...}`.
fn other(message: impl std::fmt::Display) -> String {
    serde_json::to_string(&UserError::other(message)).unwrap_or_default()
}

/// JSON for Swift, to come back through `bitspring_free`. JSON never holds a NUL byte (a NUL
/// inside a string is written `\u0000`), so the fallback is only there to never give NULL.
fn to_c(json: String) -> *mut c_char {
    CString::new(json)
        .or_else(|_| CString::new(other("an answer with a NUL byte in it")))
        .unwrap_or_default()
        .into_raw()
}

/// The C string at `s`, or None for NULL.
///
/// # Safety
/// `s` is NULL or a NUL-terminated string that stays put for the call.
unsafe fn bytes<'a>(s: *const c_char) -> Option<&'a [u8]> {
    // SAFETY: as the caller promises.
    (!s.is_null()).then(|| unsafe { CStr::from_ptr(s) }.to_bytes())
}

/// The C string at `s` as UTF-8 text, or None for NULL.
///
/// # Safety
/// As for [`bytes`].
unsafe fn text(s: *const c_char, what: &str) -> Result<Option<String>, String> {
    // SAFETY: as the caller promises.
    match unsafe { bytes(s) } {
        None => Ok(None),
        Some(b) => std::str::from_utf8(b).map(|s| Some(s.to_owned())).map_err(|_| other(format!("{what} isn't UTF-8"))),
    }
}

/// A path: the bytes the file system uses, whatever they are (as Rust's `Path` takes them on
/// Unix), or None for NULL or an empty string.
///
/// # Safety
/// As for [`bytes`].
unsafe fn path(s: *const c_char) -> Option<PathBuf> {
    // SAFETY: as the caller promises.
    unsafe { bytes(s) }.filter(|b| !b.is_empty()).map(|b| PathBuf::from(OsStr::from_bytes(b)))
}

// ---------------------------------------------------------------------------------------------
// Events
// ---------------------------------------------------------------------------------------------

/// Swift's event callback and the context it gets back, as `bitspring_start` was given them.
struct Listener {
    on_event: EventFn,
    context: *mut c_void,
}

// SAFETY: the Swift side promises (bitspring.h, README.md) that `on_event` may be called from
// any thread, from several at once, for as long as the process lives, and that `context` stays
// valid for that long and may be used from any thread (BitSpringKit passes a retained pointer to
// an object that is never released and is itself thread-safe). Rust never reads or frees
// `context`: it only passes it back.
unsafe impl Send for Listener {}
// SAFETY: as above; `Listener` is never changed after `start`.
unsafe impl Sync for Listener {}

impl Listener {
    /// Hand one event to Swift, on whatever thread the core sends it from. The strings live only
    /// for the call: Swift copies what it keeps.
    fn deliver(&self, name: &str, payload: &str) {
        let _ = catch_unwind(AssertUnwindSafe(|| {
            // Event names are ours and payloads are JSON: no NUL byte in either.
            let (Ok(name), Ok(payload)) = (CString::new(name), CString::new(payload)) else { return };
            // SAFETY: `on_event` is the function Swift gave `bitspring_start`, with the
            // arguments bitspring.h says it takes (see `Listener`'s Send and Sync).
            unsafe { (self.on_event)(name.as_ptr(), payload.as_ptr(), self.context) }
        }));
    }
}

// ---------------------------------------------------------------------------------------------
// Start
// ---------------------------------------------------------------------------------------------

/// # Safety
/// As for `bitspring_start`.
#[allow(clippy::too_many_arguments)]
unsafe fn start(
    data_dir: *const c_char,
    cache_dir: *const c_char,
    local_data_dir: *const c_char,
    document_dir: *const c_char,
    download_dir: *const c_char,
    version: *const c_char,
    on_event: Option<EventFn>,
    context: *mut c_void,
) -> Result<(), String> {
    // SAFETY (each call below): bitspring_start's caller promises NULL or a C string.
    let required = |s, what: &str| unsafe { path(s) }.ok_or_else(|| other(format!("{what} is missing")));
    let config = native::Config {
        data_dir: required(data_dir, "data_dir")?,
        cache_dir: required(cache_dir, "cache_dir")?,
        local_data_dir: required(local_data_dir, "local_data_dir")?,
        document_dir: unsafe { path(document_dir) },
        download_dir: unsafe { path(download_dir) },
        version: unsafe { text(version, "version") }?.ok_or_else(|| other("version is missing"))?,
    };
    let on_event = on_event.ok_or_else(|| other("on_event is missing"))?;
    let listener = Listener { on_event, context };
    native::start(config, Box::new(move |name, payload| listener.deliver(name, payload)))
}

/// Start the core: once per process, on the main thread. NULL when it started; otherwise the
/// error as JSON, for `bitspring_free`.
///
/// # Safety
/// Every `*const c_char` is NULL or a NUL-terminated string valid for the call (`data_dir`,
/// `cache_dir`, `local_data_dir` and `version` must not be NULL: that is an error). `on_event`
/// and `context` must be usable from any thread for the rest of the process (see `Listener`).
#[unsafe(no_mangle)]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn bitspring_start(
    data_dir: *const c_char,
    cache_dir: *const c_char,
    local_data_dir: *const c_char,
    document_dir: *const c_char,
    download_dir: *const c_char,
    version: *const c_char,
    on_event: Option<EventFn>,
    context: *mut c_void,
) -> *mut c_char {
    let result = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: as this function's caller promises.
        unsafe { start(data_dir, cache_dir, local_data_dir, document_dir, download_dir, version, on_event, context) }
    }));
    match result {
        Ok(Ok(())) => ptr::null_mut(),
        Ok(Err(error)) => to_c(error),
        Err(_) => to_c(other("the core failed to start")),
    }
}

// ---------------------------------------------------------------------------------------------
// Invoke, free, shut down
// ---------------------------------------------------------------------------------------------

/// Run `command` with `args_json` (a JSON object; NULL or "" for none). Returns the answer or
/// the error as JSON, never NULL, for `bitspring_free`; `*ok` says which. Blocks until the
/// command is done (seconds, for some); any number of threads may call it at once.
///
/// # Safety
/// `command` and `args_json` are NULL or NUL-terminated strings valid for the call; `ok` is
/// NULL or points to a `bool` Rust may write.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bitspring_invoke(command: *const c_char, args_json: *const c_char, ok: *mut bool) -> *mut c_char {
    let result = catch_unwind(AssertUnwindSafe(|| -> Result<String, String> {
        // SAFETY: as this function's caller promises.
        let command = unsafe { text(command, "the command") }?.ok_or_else(|| other("the command is missing"))?;
        // SAFETY: as this function's caller promises.
        let args = unsafe { text(args_json, "the arguments") }?.unwrap_or_default();
        native::invoke(&command, &args)
    }));
    let (json, success) = match result {
        Ok(Ok(answer)) => (answer, true),
        Ok(Err(error)) => (error, false),
        Err(_) => (other("the call failed"), false),
    };
    if !ok.is_null() {
        // SAFETY: the caller promises `ok` points to a writable `bool`.
        unsafe { ok.write(success) };
    }
    to_c(json)
}

/// Give back a string `bitspring_start` or `bitspring_invoke` returned. NULL does nothing.
///
/// # Safety
/// `json` is NULL or a pointer one of them returned, not yet freed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bitspring_free(json: *mut c_char) {
    if json.is_null() {
        return;
    }
    // SAFETY: the pointer came from `CString::into_raw` in `to_c` and is freed once.
    let _ = catch_unwind(AssertUnwindSafe(|| drop(unsafe { CString::from_raw(json) })));
}

/// The process is ending: playback stops and the DAC goes back to the system. The core itself
/// stays (a later call still answers, and a later play would open the DAC again), so call it
/// last.
#[unsafe(no_mangle)]
pub extern "C" fn bitspring_shutdown() {
    let _ = catch_unwind(native::shutdown);
}
