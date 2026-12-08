//! Android's performance hint API (ADPF: `APerformanceHint_*` in libandroid.so, Android 13+)
//! for the render thread, so the system raises the CPU's frequency for our processing when the
//! governor alone would not: with the screen off, PCM to DSD256 on a Snapdragon 7s Gen 3 went
//! from 0.54 of a core to well over 0.8 because the core stayed at a quarter of its top speed.
//!
//! A hint session is a set of threads with a target duration for one cycle of their work; after
//! each cycle we report how long it actually took. The system (the Power HAL's controller, a PID
//! on actual − target on Pixels) raises the threads' minimum CPU capacity (uclamp.min) while the
//! work takes longer than the target and lets it fall back to nothing while it takes less, so a
//! session costs no power while the work is light, and none while we report nothing (paused).
//!
//! When PCM is encoded to DSD the render thread splits the work with a helper thread (see
//! render_helper.rs): both are in the one session, and a cycle's duration is the render
//! thread's, which takes in its waits for the helper: the time the pair took for the cycle,
//! what the system has to make fast enough. So the session asks for the speed of the slower
//! of the two, on both, as the work needs it.
//!
//! Our work isn't frame-based: the render loop processes blocks of audio as fast as the ring
//! takes them. So a "cycle" here is [`CYCLE_SECS`] of audio, and what we report is the time the
//! work took scaled to that much audio. The target is [`HEADROOM`] of the cycle's real time.
//!
//! The symbols are looked up at run time (dlopen/dlsym): the app runs on Android 9 too, where a
//! link-time dependency on them would stop the library from loading. Where they're missing, or
//! the device has no hint support (`createSession` returns null), there is no session and the
//! playback runs exactly as without this.

use std::time::Duration;

/// How much audio one report covers. The render loop's block is 2048 source frames (46 ms at
/// 44.1 kHz, 11 ms at 192 kHz): reporting once 40 ms of audio is through makes one report per
/// block at 44.1/48 kHz and batches smaller blocks (high rates, the last bit of a track, the
/// tail of a long filter) into one. A cycle never covers less than this much audio, so the
/// fixed cost of a short block is never scaled up into a false alarm. At the pace of real time
/// that is about 20–25 reports a second; while the ring fills at the start, a few hundred at
/// most for a moment (and the NDK batches its calls to the system itself).
const CYCLE_SECS: f64 = 0.040;

/// The target: the work of a cycle should take this share of the cycle's real time, i.e. half a
/// core. The app steps the processing down at a load of 0.8 (`upsampling::should_step_down`),
/// so this asks for a boost well before that. With the screen on, PCM to DSD256 measured 0.54:
/// reported 21.6 ms against a 20 ms target, near neutral (a slight push). With the screen off
/// the same work took about 2.5 times as long (1.35 of a core): 54 ms against 20 ms, a hard
/// push. The controller settles where the work takes about the target, i.e. a load near 0.5,
/// if the CPU can go that fast.
const HEADROOM: f64 = 0.5;

/// The render thread's hint session.
pub(crate) struct RenderHint {
    session: sys::Session,
    /// Time in the work, and the audio it went through, since the last report.
    busy: Duration,
    audio: f64,
}

impl RenderHint {
    /// A session for the calling thread (call it on the render thread) and its `helper`
    /// thread if it has one, or None where there is none to have; the log says which, on
    /// Android.
    pub(crate) fn for_this_thread(helper: Option<i32>) -> Option<Self> {
        let target = Duration::from_secs_f64(CYCLE_SECS * HEADROOM);
        // (Should the system refuse the pair, the render thread alone is better than nothing.)
        let started = sys::start(target, helper).map(|s| (s, helper)).or_else(|why| match helper {
            Some(_) => {
                log::info!("performance hint session for the render thread and its helper: refused ({why}); trying the render thread alone");
                sys::start(target, None).map(|s| (s, None))
            }
            None => Err(why),
        });
        match started {
            Ok(((session, rate), helper)) => {
                log::info!(
                    "performance hint session for the render thread{}: on (target {} ms per {} ms of audio{})",
                    if helper.is_some() { " and its helper" } else { "" },
                    target.as_millis(),
                    (CYCLE_SECS * 1000.0).round(),
                    if rate > 0 { format!(", the system wants reports at least {:.1} ms apart", rate as f64 / 1e6) } else { String::new() },
                );
                Some(Self { session, busy: Duration::ZERO, audio: 0.0 })
            }
            Err(why) => {
                if cfg!(target_os = "android") {
                    log::info!("performance hint session for the render thread: not available ({why})");
                }
                None
            }
        }
    }

    /// Count a stretch of work: `took` to process `audio_secs` of audio. Reports once a cycle
    /// of audio is through. False: the session broke (logged); drop it and go on without.
    pub(crate) fn add(&mut self, took: Duration, audio_secs: f64) -> bool {
        self.busy += took;
        self.audio += audio_secs;
        if self.audio < CYCLE_SECS {
            return true;
        }
        // The time this work would have taken for exactly one cycle of audio.
        let actual = self.busy.as_secs_f64() * CYCLE_SECS / self.audio;
        self.busy = Duration::ZERO;
        self.audio = 0.0;
        match self.session.report(((actual * 1e9) as i64).max(1)) {
            Ok(()) => true,
            Err(e) => {
                log::warn!("performance hint session for the render thread: the system refused a report (error {e}); going on without it");
                false
            }
        }
    }
}

#[cfg(target_os = "android")]
mod sys {
    use std::ffi::{CStr, c_int, c_void};
    use std::ptr::NonNull;
    use std::sync::OnceLock;
    use std::time::Duration;

    type GetManager = unsafe extern "C" fn() -> *mut c_void;
    type CreateSession = unsafe extern "C" fn(*mut c_void, *const i32, usize, i64) -> *mut c_void;
    type PreferredRate = unsafe extern "C" fn(*mut c_void) -> i64;
    type Report = unsafe extern "C" fn(*mut c_void, i64) -> c_int;
    type Close = unsafe extern "C" fn(*mut c_void);

    struct Api {
        create: CreateSession,
        report: Report,
        close: Close,
        /// The process's `APerformanceHintManager` (it lives as long as the process).
        manager: usize,
        /// `getPreferredUpdateRateNanos`: −1 where the system has no hint support.
        preferred_rate: i64,
    }

    /// The API, looked up once per process.
    fn api() -> Result<&'static Api, &'static str> {
        static API: OnceLock<Result<Api, &'static str>> = OnceLock::new();
        API.get_or_init(load).as_ref().map_err(|e| *e)
    }

    fn load() -> Result<Api, &'static str> {
        // SAFETY: dlopen/dlsym with NUL-terminated names; libandroid.so is never closed, so
        // the function pointers stay valid. Each symbol is transmuted to its NDK signature
        // (android/performance_hint.h).
        unsafe {
            let lib = libc::dlopen(c"libandroid.so".as_ptr(), libc::RTLD_NOW);
            if lib.is_null() {
                return Err("libandroid.so didn't load");
            }
            let sym = |name: &CStr| libc::dlsym(lib, name.as_ptr());
            let get_manager = sym(c"APerformanceHint_getManager");
            let create = sym(c"APerformanceHint_createSession");
            let rate = sym(c"APerformanceHint_getPreferredUpdateRateNanos");
            let report = sym(c"APerformanceHint_reportActualWorkDuration");
            let close = sym(c"APerformanceHint_closeSession");
            if [get_manager, create, rate, report, close].iter().any(|p| p.is_null()) {
                return Err("no APerformanceHint in libandroid.so: Android before 13");
            }
            let get_manager = std::mem::transmute::<*mut c_void, GetManager>(get_manager);
            let rate = std::mem::transmute::<*mut c_void, PreferredRate>(rate);
            let manager = get_manager();
            if manager.is_null() {
                return Err("APerformanceHint_getManager returned null");
            }
            Ok(Api {
                create: std::mem::transmute::<*mut c_void, CreateSession>(create),
                report: std::mem::transmute::<*mut c_void, Report>(report),
                close: std::mem::transmute::<*mut c_void, Close>(close),
                manager: manager as usize,
                preferred_rate: rate(manager),
            })
        }
    }

    /// A hint session for one thread. Not Send: it is made, used and closed on that thread
    /// (the NDK's session calls aren't thread-safe).
    pub(super) struct Session {
        ptr: NonNull<c_void>,
        api: &'static Api,
    }

    /// A session for the calling thread (and `helper`, another thread of this process) with
    /// `target` per cycle, and the system's preferred rate of reports in ns.
    pub(super) fn start(target: Duration, helper: Option<i32>) -> Result<(Session, i64), &'static str> {
        let api = api()?;
        // SAFETY: a plain syscall.
        let tids: [i32; 2] = [unsafe { libc::gettid() }, helper.unwrap_or(0)];
        let n = if helper.is_some() { 2 } else { 1 };
        // SAFETY: the manager from getManager, `n` valid tids of this process, a positive target.
        let ptr = unsafe { (api.create)(api.manager as *mut c_void, tids.as_ptr(), n, target.as_nanos() as i64) };
        let ptr = NonNull::new(ptr).ok_or("the system offers no hint sessions on this device: createSession returned null")?;
        Ok((Session { ptr, api }, api.preferred_rate))
    }

    impl Session {
        /// Report one cycle's actual duration (ns, > 0). Err: the errno the NDK returned.
        pub(super) fn report(&self, nanos: i64) -> Result<(), i32> {
            // SAFETY: a live session, used on the thread that made it.
            match unsafe { (self.api.report)(self.ptr.as_ptr(), nanos) } {
                0 => Ok(()),
                e => Err(e),
            }
        }
    }

    impl Drop for Session {
        fn drop(&mut self) {
            // SAFETY: a live session, closed once.
            unsafe { (self.api.close)(self.ptr.as_ptr()) }
        }
    }
}

/// A session that holds the USB output's streaming thread (see usb_audio/stream.rs) for as
/// long as it lives, so the scheduler ranks that thread with the render thread's.
///
/// Measured on a Snapdragon 7s Gen 3 (Qualcomm's WALT scheduler): the threads of a hint
/// session went ahead of the streaming thread whatever the nice values (−16 against its −19).
/// Waking for its next block, the render helper took the CPU from the streaming thread mid-refill
/// and kept it 8–15 ms, 190 times a minute while encoding PCM to DSD128, which ran the
/// transfer queue dry. With the streaming thread in a session of its own: one such gap in four
/// minutes. Nothing is reported to it: the session is there for the ranking, not to ask for
/// a faster CPU (the thread's work is a fraction of a millisecond every 2 ms).
#[cfg(any(target_os = "android", target_os = "linux", test))]
pub(crate) struct StreamingHint(#[allow(dead_code)] sys::Session);

#[cfg(any(target_os = "android", target_os = "linux", test))]
impl StreamingHint {
    /// For the calling thread; None where the system has no sessions (the reason is logged
    /// once, on Android).
    pub(crate) fn for_this_thread() -> Option<Self> {
        static TOLD: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
        match sys::start(STREAMING_TARGET, None) {
            Ok((session, _)) => Some(Self(session)),
            Err(why) => {
                if cfg!(target_os = "android") && !TOLD.swap(true, std::sync::atomic::Ordering::Relaxed) {
                    log::info!("performance hint session for the USB streaming thread: not available ({why})");
                }
                None
            }
        }
    }
}

/// The streaming thread's cycle: one 2 ms transfer.
#[cfg(any(target_os = "android", target_os = "linux", test))]
const STREAMING_TARGET: Duration = Duration::from_millis(2);

#[cfg(not(target_os = "android"))]
mod sys {
    use std::time::Duration;

    /// No sessions off Android.
    pub(super) enum Session {}

    pub(super) fn start(_target: Duration, _helper: Option<i32>) -> Result<(Session, i64), &'static str> {
        Err("Android only")
    }

    impl Session {
        pub(super) fn report(&self, _nanos: i64) -> Result<(), i32> {
            match *self {}
        }
    }
}

