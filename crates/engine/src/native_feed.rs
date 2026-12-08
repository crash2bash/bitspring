//! What a native DSD stream on our USB driver plays: the playback attached to it now, or DSD
//! idle.
//!
//! A native stream outlives the players that come and go on it (the warm stream: the DAC stays
//! locked in DSD between tracks, so a skip or a new album at the same rate starts with no
//! stream restart, no alt-0 toggle, no lead-in and no relay click). The stream's render
//! callback takes the attached playback with `try_lock`, so the streaming thread never waits:
//! a transfer it can't take the slot for stays idle. The control side swaps the playback under
//! the lock, so one detached is never read again.
//!
//! Builds and is tested everywhere; only Android drives USB DACs itself.

use std::sync::{Arc, Mutex};

use crate::output::Shared;
use crate::usb_audio::dsd::{DsdLayout, NativePacker};
use crate::usb_audio::stream::{Fill, OnError, Render};
use crate::usb_audio::UsbAudioError;

/// Told why the stream died, while a playback is attached.
pub(crate) type OnFail = Box<dyn Fn(UsbAudioError) + Send>;

struct Attached {
    /// The attached playback's state; null when none is.
    shared: *const Shared,
    on_fail: Option<OnFail>,
    /// Counts attachments: a byte the packer carries belongs to the playback before.
    generation: u64,
}

pub(crate) struct NativeFeed {
    slot: Mutex<Attached>,
}

// SAFETY: `shared` is only dereferenced under the lock, and `attach`'s caller keeps it valid
// until it is detached (which takes the lock). `Shared` is what the streaming thread renders
// from for every other stream too.
unsafe impl Send for NativeFeed {}
unsafe impl Sync for NativeFeed {}

impl NativeFeed {
    pub(crate) fn new() -> Arc<Self> {
        Arc::new(Self { slot: Mutex::new(Attached { shared: std::ptr::null(), on_fail: None, generation: 0 }) })
    }

    fn slot(&self) -> std::sync::MutexGuard<'_, Attached> {
        self.slot.lock().unwrap_or_else(|p| p.into_inner())
    }

    /// Play `shared` from the next transfer on, in place of whatever played. `on_fail` is told
    /// if the stream dies while it is attached.
    ///
    /// # Safety
    /// `shared` must stay valid until [`NativeFeed::detach`] (or the next `attach`) returns.
    pub(crate) unsafe fn attach(&self, shared: &Shared, on_fail: OnFail) {
        shared.mark_native();
        let mut a = self.slot();
        a.shared = shared;
        a.on_fail = Some(on_fail);
        a.generation += 1;
    }

    /// Play idle from the next transfer on. When it returns, the playback that was attached is
    /// not read any more (a render under way has finished).
    pub(crate) fn detach(&self) {
        let mut a = self.slot();
        a.shared = std::ptr::null();
        a.on_fail = None;
        a.generation += 1;
    }

    /// A playback is attached.
    #[cfg(test)]
    pub(crate) fn is_attached(&self) -> bool {
        !self.slot().shared.is_null()
    }

    /// The stream's render callback, writing in `layout` for `channels` channels.
    pub(crate) fn render(self: &Arc<Self>, layout: DsdLayout, channels: usize) -> Render {
        let feed = self.clone();
        let mut packer = NativePacker::new(layout, channels);
        let mut seen = 0;
        Box::new(move |data: &mut [u8], _frames: usize, fill: Fill| {
            // (The transfer comes filled with idle: what isn't written stays DSD silence.)
            let a = match feed.slot.try_lock() {
                Ok(a) => a,
                Err(std::sync::TryLockError::Poisoned(p)) => p.into_inner(),
                Err(std::sync::TryLockError::WouldBlock) => {
                    // Being swapped: idle this once, and nothing carried over the swap.
                    packer.reset();
                    return;
                }
            };
            if a.generation != seen {
                seen = a.generation;
                packer.reset();
            }
            // SAFETY: valid while attached (see `attach`), and we hold the lock.
            match (unsafe { a.shared.as_ref() }, fill) {
                (Some(shared), Fill::Audio) => {
                    shared.render_native(data, &mut packer);
                }
                // The lead-in, or nothing attached: idle.
                _ => packer.reset(),
            }
        })
    }

    /// The stream's error callback: tells the playback attached when it dies, if any.
    pub(crate) fn on_error(self: &Arc<Self>) -> OnError {
        let feed = self.clone();
        Box::new(move |e: UsbAudioError| {
            if let Some(f) = &feed.slot().on_fail {
                f(e);
            }
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::output::tests::wire_pins::{dop_track, playback};

    fn transfer(layout: DsdLayout, frames: usize) -> Vec<u8> {
        vec![layout.idle(); frames * 2 * layout.subslot_bytes()]
    }

    /// Nothing attached: idle. Attached: the music. Detached: idle again, and the playback
    /// isn't read after `detach` returns (it is dropped right after).
    #[test]
    fn plays_what_is_attached() {
        let layout = DsdLayout::U32_BE;
        let feed = NativeFeed::new();
        let mut render = feed.render(layout, 2);
        let mut data = transfer(layout, 64);
        render(&mut data, 64, Fill::Audio);
        assert!(data.iter().all(|&b| b == layout.idle()));

        let p = playback(&dop_track(10_000, 7), false);
        let failed = Arc::new(Mutex::new(None));
        let f = failed.clone();
        // SAFETY: detached below, before `p` drops.
        unsafe { feed.attach(p.shared(), Box::new(move |e| *f.lock().unwrap() = Some(e))) };
        assert!(feed.is_attached());
        render(&mut data, 64, Fill::Audio);
        assert!(data.iter().any(|&b| b != layout.idle()));
        assert!(p.position_secs() > 0.0);

        // The lead-in takes nothing from the music.
        let at = p.position_secs();
        let mut data = transfer(layout, 64);
        render(&mut data, 64, Fill::Idle);
        assert!(data.iter().all(|&b| b == layout.idle()));
        assert_eq!(p.position_secs(), at);

        feed.on_error()(UsbAudioError::DeviceGone);
        assert_eq!(*failed.lock().unwrap(), Some(UsbAudioError::DeviceGone));

        feed.detach();
        drop(p);
        assert!(!feed.is_attached());
        let mut data = transfer(layout, 64);
        render(&mut data, 64, Fill::Audio);
        assert!(data.iter().all(|&b| b == layout.idle()));
        // No one to tell now.
        feed.on_error()(UsbAudioError::DeviceGone);
    }

    /// A byte carried over (one-byte words) belongs to the playback before a swap: the next
    /// one starts on its own first byte.
    #[test]
    fn nothing_carries_over_a_swap() {
        let layout = DsdLayout::U8;
        let feed = NativeFeed::new();
        let mut render = feed.render(layout, 2);
        let (a, b) = (playback(&dop_track(10_000, 1), false), playback(&dop_track(10_000, 2), false));
        // SAFETY: both stay alive until the end of the test, after the last render.
        unsafe { feed.attach(a.shared(), Box::new(|_| {})) };
        // An odd number of bytes per channel: a byte carried.
        let mut data = transfer(layout, 63);
        render(&mut data, 63, Fill::Audio);
        unsafe { feed.attach(b.shared(), Box::new(|_| {})) };
        let mut data = transfer(layout, 2);
        render(&mut data, 2, Fill::Audio);
        // b's first payload (two bytes per channel), not a's carried byte.
        let c = playback(&dop_track(10_000, 2), false);
        let mut want = transfer(layout, 2);
        c.shared().render_native(&mut want, &mut NativePacker::new(layout, 2));
        assert_eq!(data, want);
        feed.detach();
    }
}
