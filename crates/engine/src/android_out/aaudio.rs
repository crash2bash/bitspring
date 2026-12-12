//! A raw AAudio output stream, for the native-rate path (see [`crate::native_rate`]).
//!
//! The ndk crate's `AudioStream` hides its pointer, and the getters that prove the output's
//! real rate (`AAudioStream_getHardwareSampleRate/Format/ChannelCount`) are Android 14 API:
//! linking them would keep the app from loading on older Android (minSdk 28). So this opens
//! the stream through ndk-sys, calling only API 28 functions, and looks those three up in
//! libaaudio.so at run time.

use std::ffi::{CStr, c_void};
use std::ptr::NonNull;
use std::sync::OnceLock;

use ndk_sys as ffi;

use crate::native_rate::{HARDWARE_SDK, Hardware};

/// Called on AAudio's real-time thread with the buffer and its length in frames. Must fill
/// it whole, quickly, without locks.
pub(super) type DataFn = Box<dyn Fn(*mut c_void, i32) + Send + Sync>;
/// Called on another AAudio thread when the stream fails (an AAudio result code). Must not
/// close or stop the stream.
pub(super) type ErrorFn = Box<dyn Fn(i32) + Send + Sync>;

struct Callbacks {
    data: DataFn,
    error: ErrorFn,
}

/// What to open: a shared output stream with no performance mode (output flags NONE: what the
/// vendors' direct routes take), usage media, content music.
pub(super) struct Config {
    pub device_id: i32,
    pub rate: u32,
    pub channels: u32,
    /// AAudio format code.
    pub format: i32,
}

/// An open stream; closed when dropped.
pub(super) struct Stream {
    ptr: NonNull<ffi::AAudioStream>,
    /// Handed to AAudio as the callbacks' user data: lives until after the stream is closed
    /// (dropped after `Drop::drop` closes it).
    _callbacks: Box<Callbacks>,
}

// SAFETY: an AAudio stream may be controlled from any thread; the callbacks are Send + Sync.
unsafe impl Send for Stream {}
unsafe impl Sync for Stream {}

/// AAudio's text for a result code.
pub(super) fn result_text(code: i32) -> String {
    // SAFETY: returns a static string for any code.
    let p = unsafe { ffi::AAudio_convertResultToText(code) };
    if p.is_null() {
        return format!("AAudio error {code}");
    }
    unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()
}

unsafe extern "C" fn on_data(_stream: *mut ffi::AAudioStream, user: *mut c_void, data: *mut c_void, frames: i32) -> i32 {
    // SAFETY: `user` is the stream's boxed callbacks, alive until it is closed.
    let cb = unsafe { &*(user as *const Callbacks) };
    (cb.data)(data, frames);
    ffi::AAUDIO_CALLBACK_RESULT_CONTINUE as i32
}

unsafe extern "C" fn on_error(_stream: *mut ffi::AAudioStream, user: *mut c_void, error: i32) {
    // SAFETY: as above.
    let cb = unsafe { &*(user as *const Callbacks) };
    (cb.error)(error);
}

/// Open a stream. Err: AAudio's reason.
pub(super) fn open(config: &Config, data: DataFn, error: ErrorFn) -> Result<Stream, String> {
    let callbacks = Box::new(Callbacks { data, error });
    let user = &*callbacks as *const Callbacks as *mut c_void;
    let mut builder: *mut ffi::AAudioStreamBuilder = std::ptr::null_mut();
    // SAFETY: plain AAudio calls (all API 26-28) on a builder we create and delete here.
    unsafe {
        let r = ffi::AAudio_createStreamBuilder(&mut builder);
        if r != ffi::AAUDIO_OK || builder.is_null() {
            return Err(result_text(r));
        }
        ffi::AAudioStreamBuilder_setDirection(builder, ffi::AAUDIO_DIRECTION_OUTPUT as i32);
        ffi::AAudioStreamBuilder_setDeviceId(builder, config.device_id);
        ffi::AAudioStreamBuilder_setSampleRate(builder, config.rate as i32);
        ffi::AAudioStreamBuilder_setChannelCount(builder, config.channels as i32);
        ffi::AAudioStreamBuilder_setFormat(builder, config.format);
        ffi::AAudioStreamBuilder_setSharingMode(builder, ffi::AAUDIO_SHARING_MODE_SHARED as i32);
        ffi::AAudioStreamBuilder_setPerformanceMode(builder, ffi::AAUDIO_PERFORMANCE_MODE_NONE as i32);
        ffi::AAudioStreamBuilder_setUsage(builder, ffi::AAUDIO_USAGE_MEDIA as i32);
        ffi::AAudioStreamBuilder_setContentType(builder, ffi::AAUDIO_CONTENT_TYPE_MUSIC as i32);
        ffi::AAudioStreamBuilder_setDataCallback(builder, Some(on_data), user);
        ffi::AAudioStreamBuilder_setErrorCallback(builder, Some(on_error), user);
        let mut stream: *mut ffi::AAudioStream = std::ptr::null_mut();
        let r = ffi::AAudioStreamBuilder_openStream(builder, &mut stream);
        ffi::AAudioStreamBuilder_delete(builder);
        match NonNull::new(stream) {
            Some(ptr) if r == ffi::AAUDIO_OK => Ok(Stream { ptr, _callbacks: callbacks }),
            Some(ptr) => {
                ffi::AAudioStream_close(ptr.as_ptr());
                Err(result_text(r))
            }
            None => Err(if r == ffi::AAUDIO_OK { "AAudio returned no stream".into() } else { result_text(r) }),
        }
    }
}

type GetI32 = unsafe extern "C" fn(*mut ffi::AAudioStream) -> i32;

/// The Android 14 getters, found in libaaudio.so at run time.
struct HardwareFns {
    rate: GetI32,
    format: GetI32,
    channels: GetI32,
}

fn hardware_fns() -> Option<&'static HardwareFns> {
    static FNS: OnceLock<Option<HardwareFns>> = OnceLock::new();
    FNS.get_or_init(|| {
        // SAFETY: dlopen/dlsym of the system library; the handle is kept for the process's
        // life (the library is loaded already: we link it), so the pointers stay valid.
        unsafe {
            let lib = libc::dlopen(c"libaaudio.so".as_ptr(), libc::RTLD_NOW);
            if lib.is_null() {
                return None;
            }
            let sym = |name: &CStr| libc::dlsym(lib, name.as_ptr());
            let (rate, format, channels) = (
                sym(c"AAudioStream_getHardwareSampleRate"),
                sym(c"AAudioStream_getHardwareFormat"),
                sym(c"AAudioStream_getHardwareChannelCount"),
            );
            if rate.is_null() || format.is_null() || channels.is_null() {
                return None;
            }
            Some(HardwareFns {
                rate: std::mem::transmute::<*mut c_void, GetI32>(rate),
                format: std::mem::transmute::<*mut c_void, GetI32>(format),
                channels: std::mem::transmute::<*mut c_void, GetI32>(channels),
            })
        }
    })
    .as_ref()
}

/// Android can report the output's real configuration: SDK 34+ and the getters found.
pub(super) fn can_report_hardware(sdk: i32) -> bool {
    sdk >= HARDWARE_SDK && hardware_fns().is_some()
}

impl Stream {
    fn raw(&self) -> *mut ffi::AAudioStream {
        self.ptr.as_ptr()
    }

    pub fn sample_rate(&self) -> u32 {
        // SAFETY: an open stream.
        unsafe { ffi::AAudioStream_getSampleRate(self.raw()) }.max(0) as u32
    }

    /// AAudio format code.
    pub fn format(&self) -> i32 {
        unsafe { ffi::AAudioStream_getFormat(self.raw()) }
    }

    pub fn channel_count(&self) -> u32 {
        unsafe { ffi::AAudioStream_getChannelCount(self.raw()) }.max(0) as u32
    }

    /// The output Android actually opened the stream on (the builder's device id is only a
    /// request).
    pub fn device_id(&self) -> i32 {
        unsafe { ffi::AAudioStream_getDeviceId(self.raw()) }
    }

    /// The output's real configuration at open, where Android reports it (see
    /// [`can_report_hardware`]).
    pub fn hardware(&self, sdk: i32) -> Option<Hardware> {
        if sdk < HARDWARE_SDK {
            return None;
        }
        let f = hardware_fns()?;
        // SAFETY: the symbols have these signatures (AAudio.h), on an open stream.
        let (rate, format, channels) = unsafe { ((f.rate)(self.raw()), (f.format)(self.raw()), (f.channels)(self.raw())) };
        Hardware::from_raw(rate, format, channels)
    }

    pub fn request_start(&self) -> Result<(), String> {
        let r = unsafe { ffi::AAudioStream_requestStart(self.raw()) };
        if r == ffi::AAUDIO_OK { Ok(()) } else { Err(result_text(r)) }
    }

    pub fn request_stop(&self) {
        unsafe { ffi::AAudioStream_requestStop(self.raw()) };
    }
}

impl Drop for Stream {
    fn drop(&mut self) {
        // SAFETY: closed once, here, not from a callback; AAudio stops calling the callbacks
        // before this returns, and only then do they drop.
        unsafe { ffi::AAudioStream_close(self.raw()) };
    }
}
