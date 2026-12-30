//! A clock that goes on while the device sleeps.
//!
//! `Instant` stands still while an Android phone, an iPhone or a Mac is asleep: a sleep timer
//! counted with it, set before the music was paused for the night, would still have its
//! minutes left in the morning.

use std::time::Duration;

/// Time since a fixed moment (the device's start, or this program's), the device's sleep
/// included. Never goes back, whatever happens to the time of day.
pub fn now() -> Duration {
    #[cfg(any(target_os = "android", target_os = "linux", target_os = "macos", target_os = "ios"))]
    {
        // Linux's own monotonic clock stops in sleep, Apple's doesn't.
        #[cfg(any(target_os = "android", target_os = "linux"))]
        const CLOCK: libc::clockid_t = libc::CLOCK_BOOTTIME;
        #[cfg(any(target_os = "macos", target_os = "ios"))]
        const CLOCK: libc::clockid_t = libc::CLOCK_MONOTONIC;
        let mut t = libc::timespec { tv_sec: 0, tv_nsec: 0 };
        // SAFETY: `t` is a valid timespec for the call to fill in.
        if unsafe { libc::clock_gettime(CLOCK, &mut t) } == 0 {
            return Duration::new(t.tv_sec as u64, t.tv_nsec as u32);
        }
    }
    // (Windows: its `Instant` counts sleep.)
    static START: std::sync::OnceLock<std::time::Instant> = std::sync::OnceLock::new();
    START.get_or_init(std::time::Instant::now).elapsed()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn it_goes_on() {
        let before = now();
        std::thread::sleep(Duration::from_millis(20));
        let passed = now() - before;
        assert!(passed >= Duration::from_millis(19), "{passed:?}");
        assert!(passed < Duration::from_secs(5), "{passed:?}");
    }
}
