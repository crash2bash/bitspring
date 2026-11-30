//! A second thread for the render thread's heaviest work, PCM to DSD: the channels are split
//! in two halves, the render thread runs the first half itself and this thread the second, at
//! the same time ([`Helper::join`]). Measured on the encoder (test
//! `dsd_encode::tests::stage_split`), the modulator is 63–76 % of its work, the interpolation
//! the rest, and with the standard filter the chain's upsampling to the wire rate adds about
//! half as much again: all of it per channel, so all of it splits (see `output::Chains`).
//!
//! One helper per playback that encodes, started with it and stopped with its render thread
//! (which owns it: it can't outlive what it works on). Between jobs it waits, parked; a job is
//! a closure on the render thread's stack, run while the render thread waits for it, so
//! nothing is allocated per job and no lock is held: the hand-off is two counters and a
//! park/unpark each way.
//!
//! Why this can't deadlock or stall: the helper only ever waits for a job, and the render
//! thread only waits for the one job it has just posted, which the helper runs to the end
//! without waiting for anything (a panic in it is caught and passed back). A slow helper (a
//! slow core, the scheduler) makes the render thread wait that much longer for its block,
//! which [`crate::output::Playback::load`] then shows, as a slow render thread would; nothing
//! else waits on it.

use std::cell::UnsafeCell;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::thread::{JoinHandle, Thread};

/// How long to keep checking the other side's counter before parking. The two halves take
/// about the same time, so the one that finishes first often has only microseconds to wait,
/// and the second job of a block follows the first after the render thread's short serial
/// part (the EQ, the clamp, the fade); this covers those without a trip through the kernel
/// and its wake-up latency, and costs at most this much of a core when the wait is longer
/// (twice per block of ~46 ms: well under 1 %).
const SPIN: std::time::Duration = std::time::Duration::from_micros(50);

/// A job: the closure the render thread posted, its lifetime erased (see [`Helper::join`]).
type Job = *mut (dyn FnMut() + Send + 'static);

struct Shared {
    /// The posted job and the thread waiting for it. Written by the caller only while the
    /// helper is idle (`done == posted`), taken by the helper after it sees `posted` move and
    /// before it stores `done`: `posted` and `done` order the two.
    slot: UnsafeCell<Option<(Job, Thread)>>,
    /// Jobs posted, and jobs done.
    posted: AtomicU64,
    done: AtomicU64,
    /// The last job panicked (caught on the helper; the caller panics in its place).
    panicked: AtomicBool,
    quit: AtomicBool,
    /// Tests: how long the helper sleeps before each job (a slow core).
    #[cfg(test)]
    delay: std::time::Duration,
}

// SAFETY: `slot` is handed over by the `posted`/`done` protocol above (one side at a time);
// the job in it is `Send`, and the caller waits for it to be done before its borrows end.
unsafe impl Send for Shared {}
unsafe impl Sync for Shared {}

/// The helper thread of one render thread.
pub(crate) struct Helper {
    shared: Arc<Shared>,
    thread: Option<JoinHandle<()>>,
    /// Its kernel thread id, where one is needed (Android: the performance hint session).
    tid: Option<i32>,
}

impl Helper {
    /// Start the thread: `setup` runs on it first (the priority the render thread gets), then
    /// it turns flush-to-zero on, as the render thread does for its whole life (the halves must
    /// compute exactly what the render thread would: denormals flushed alike).
    pub(crate) fn start(setup: fn()) -> std::io::Result<Self> {
        Self::spawn(setup, Shared::new())
    }

    #[cfg(test)]
    pub(crate) fn start_slowed(setup: fn(), delay: std::time::Duration) -> std::io::Result<Self> {
        Self::spawn(setup, Shared { delay, ..Shared::new() })
    }

    fn spawn(setup: fn(), shared: Shared) -> std::io::Result<Self> {
        let shared = Arc::new(shared);
        let (tx, rx) = std::sync::mpsc::sync_channel(1);
        let s = shared.clone();
        let thread = std::thread::Builder::new().name("hifi-render-2".into()).spawn(move || {
            setup();
            let _ftz = crate::fpu::FlushDenormals::on();
            let _ = tx.send(tid());
            s.serve();
        })?;
        // (A setup that panicked drops `tx`: no tid, and the thread is gone: report it.)
        let Ok(tid) = rx.recv() else {
            let _ = thread.join();
            return Err(std::io::Error::other("the render helper didn't start"));
        };
        Ok(Self { shared, thread: Some(thread), tid })
    }

    pub(crate) fn tid(&self) -> Option<i32> {
        self.tid
    }

    /// Run `a` on this thread and `b` on the helper, at the same time; return once both are
    /// done (also when `a` panics: `b` borrows from the caller's stack). A panic in `b` is
    /// raised here.
    pub(crate) fn join<A: FnOnce(), B: FnOnce() + Send>(&mut self, a: A, b: B) {
        let mut b = Some(b);
        let mut call = move || {
            if let Some(b) = b.take() {
                b()
            }
        };
        let job: *mut (dyn FnMut() + Send + '_) = &mut call;
        // SAFETY: only the lifetime is erased. The helper calls the job before it stores
        // `done`, and `Wait` (dropped on return and on unwinding alike) doesn't let this frame
        // end, with `call` and what `b` borrows, before `done` reaches this job.
        let job = unsafe { std::mem::transmute::<*mut (dyn FnMut() + Send + '_), Job>(job) };
        let sh = &*self.shared;
        // (Left set by a join whose own half panicked too.)
        sh.panicked.store(false, Ordering::Relaxed);
        // SAFETY: the helper is idle (`&mut self`: no other job is posted; the last one was
        // waited for), so it doesn't touch the slot until `posted` moves.
        unsafe { *sh.slot.get() = Some((job, std::thread::current())) };
        let n = sh.posted.fetch_add(1, Ordering::Release) + 1;
        self.thread.as_ref().expect("running").thread().unpark();
        let wait = Wait { shared: sh, n };
        a();
        drop(wait);
        if sh.panicked.swap(false, Ordering::Relaxed) {
            panic!("the render helper's half of the work panicked");
        }
    }
}

/// Waits for job `n` to be done, when dropped.
struct Wait<'a> {
    shared: &'a Shared,
    n: u64,
}

impl Drop for Wait<'_> {
    fn drop(&mut self) {
        let done = || self.shared.done.load(Ordering::Acquire) == self.n;
        // (Each round: park until the helper's unpark; a token left from before just makes
        // it look again.)
        while !spin_until(done) {
            std::thread::park();
        }
    }
}

impl Drop for Helper {
    fn drop(&mut self) {
        // No job is posted (`join` waits for its own), so the helper is waiting for one.
        self.shared.quit.store(true, Ordering::Release);
        if let Some(t) = self.thread.take() {
            t.thread().unpark();
            let _ = t.join();
        }
    }
}

impl Shared {
    fn new() -> Self {
        Self {
            slot: UnsafeCell::new(None),
            posted: AtomicU64::new(0),
            done: AtomicU64::new(0),
            panicked: AtomicBool::new(false),
            quit: AtomicBool::new(false),
            #[cfg(test)]
            delay: std::time::Duration::ZERO,
        }
    }

    /// The helper's loop: each job as it is posted, until told to quit.
    fn serve(&self) {
        let mut seen = 0;
        loop {
            let posted = self.posted.load(Ordering::Acquire);
            if posted != seen {
                seen = posted;
                // SAFETY: `posted` moved: the caller has put a job in the slot and won't
                // touch it again before `done` says this job is through.
                if let Some((job, waiter)) = unsafe { (*self.slot.get()).take() } {
                    #[cfg(test)]
                    std::thread::sleep(self.delay);
                    // SAFETY: the job is alive until `done` is stored (see `Helper::join`).
                    if catch_unwind(AssertUnwindSafe(|| unsafe { (*job)() })).is_err() {
                        self.panicked.store(true, Ordering::Relaxed);
                    }
                    self.done.store(posted, Ordering::Release);
                    waiter.unpark();
                } else {
                    self.done.store(posted, Ordering::Release);
                }
                continue;
            }
            if self.quit.load(Ordering::Acquire) {
                return;
            }
            // The second job of a block follows the first within microseconds: look for it
            // a moment before parking.
            if !spin_until(|| self.posted.load(Ordering::Acquire) != seen || self.quit.load(Ordering::Acquire)) {
                std::thread::park();
            }
        }
    }
}

/// True as soon as `ready` is; false once [`SPIN`] has passed without.
#[inline]
fn spin_until(ready: impl Fn() -> bool) -> bool {
    let start = std::time::Instant::now();
    loop {
        for _ in 0..64 {
            if ready() {
                return true;
            }
            std::hint::spin_loop();
        }
        if start.elapsed() >= SPIN {
            return ready();
        }
    }
}

#[cfg(target_os = "android")]
fn tid() -> Option<i32> {
    // SAFETY: a plain syscall.
    Some(unsafe { libc::gettid() })
}

#[cfg(not(target_os = "android"))]
fn tid() -> Option<i32> {
    None
}

/// `a` then `b` on this thread, or both at once with the helper.
pub(crate) fn join(helper: Option<&mut Helper>, a: impl FnOnce(), b: impl FnOnce() + Send) {
    match helper {
        Some(h) => h.join(a, b),
        None => {
            a();
            b();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{Duration, Instant};

    fn nothing() {}

    #[test]
    fn both_halves_run_and_borrow() {
        let mut h = Helper::start(nothing).unwrap();
        let (mut x, mut y) = (vec![0u64; 1000], vec![0u64; 1000]);
        for round in 1..=2000u64 {
            h.join(|| x.iter_mut().for_each(|v| *v += round), || y.iter_mut().for_each(|v| *v += 2 * round));
        }
        let sum = 2000 * 2001 / 2;
        assert!(x.iter().all(|&v| v == sum) && y.iter().all(|&v| v == 2 * sum));
    }

    /// A helper far slower than the caller: every join still waits for it, and nothing
    /// deadlocks.
    #[test]
    fn a_slow_helper_is_waited_for() {
        let mut h = Helper::start_slowed(nothing, Duration::from_millis(3)).unwrap();
        let mut n = 0;
        let t = Instant::now();
        for _ in 0..20 {
            let mut got = false;
            h.join(|| n += 1, || got = true);
            assert!(got);
        }
        assert_eq!(n, 20);
        assert!(t.elapsed() >= Duration::from_millis(60));
    }

    #[test]
    fn a_panic_in_the_helpers_half_reaches_the_caller() {
        let mut h = Helper::start(nothing).unwrap();
        let r = catch_unwind(AssertUnwindSafe(|| h.join(|| (), || panic!("boom"))));
        assert!(r.is_err());
        // And it serves on.
        let mut ok = false;
        h.join(|| (), || ok = true);
        assert!(ok);
    }

    /// A panic in the caller's half waits for the helper's before it unwinds past what that
    /// half borrows.
    #[test]
    fn a_panic_in_the_callers_half_waits_for_the_helper() {
        let mut h = Helper::start_slowed(nothing, Duration::from_millis(20)).unwrap();
        let mut v = [0u8; 16];
        let r = catch_unwind(AssertUnwindSafe(|| h.join(|| panic!("boom"), || v.fill(7))));
        assert!(r.is_err());
        assert!(v.iter().all(|&b| b == 7));
    }

    #[test]
    fn dropped_idle_it_stops_at_once() {
        let h = Helper::start(nothing).unwrap();
        let t = Instant::now();
        drop(h);
        assert!(t.elapsed() < Duration::from_secs(1));
    }
}
