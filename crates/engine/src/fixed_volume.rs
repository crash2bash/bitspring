//! Outputs the listener wants at full volume (a DAC with a volume control of its own, which the
//! computer's shouldn't turn down as well): while music of ours sounds on one, its own volume is
//! at 100 %, and goes back there when something else moves it (the volume keys, the system's
//! slider). In a pause and between playbacks it is nobody's business but the listener's.
//!
//! Core Audio tells of a change on a thread of its own, where setting the volume again could
//! wait for itself; so the notice only wakes a thread of ours, which looks and sets.

use std::collections::{HashMap, HashSet};
use std::sync::mpsc::{Sender, channel};
use std::sync::{Mutex, MutexGuard, OnceLock};
use std::time::{Duration, Instant};

/// Full volume, as near as a device's own steps read back.
const FULL: f32 = 0.995;

/// A device's own volume, as this module needs it.
pub(crate) trait Volume: Copy + Eq + std::hash::Hash + Send + 'static {
    fn uid(self) -> Option<String>;
    /// It may have a volume control of its own: only then is it ever put at full volume,
    /// whatever the list says (a settings backup may name any output).
    fn may_be_fixed(self) -> bool;
    fn read(self) -> Option<f32>;
    fn write(self, level: f32) -> bool;
}

/// Looks at a device below full volume, at the same level each time, before it is taken for one
/// that goes no higher. (More than one: a device may tell of the change before it is made.)
const TRIES: u32 = 3;

/// How long a playback waits, before it sounds, for its device to be at full volume: a change
/// may be carried out after the call that asks for it.
const SETTLES: Duration = Duration::from_millis(200);

/// The outputs (uids) at full volume, and the devices sounding now.
struct State<D> {
    fixed: HashSet<String>,
    /// How many of our playbacks sound on each: one may start before the one before it has let
    /// go. A playback paused, or at its end, isn't among them.
    sounding: HashMap<D, usize>,
    /// Where a device was found below full volume, and how many times running: one that stops
    /// short isn't asked for ever (its own answer is a change, too).
    short: HashMap<D, (f32, u32)>,
}

/// Everything happens under its one lock, the devices' reads and writes included: once an output
/// is let go or a playback has stopped, no write of ours is still on its way.
pub(crate) struct Keeper<D>(Mutex<State<D>>);

impl<D: Volume> Keeper<D> {
    fn new() -> Self {
        Self(Mutex::new(State { fixed: HashSet::new(), sounding: HashMap::new(), short: HashMap::new() }))
    }

    fn state(&self) -> MutexGuard<'_, State<D>> {
        self.0.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn is_fixed(&self, device: D) -> bool {
        self.state().is_fixed(device)
    }

    /// These outputs from now on, and no others.
    fn fix(&self, uids: HashSet<String>) {
        let mut s = self.state();
        s.fixed = uids;
        s.short.clear();
        let now: Vec<D> = s.sounding.keys().copied().collect();
        for d in now {
            s.look(d);
        }
    }

    /// A playback on `device` is about to sound: full volume before it does.
    fn started(&self, device: D) {
        let mut s = self.state();
        *s.sounding.entry(device).or_default() += 1;
        if s.look(device) {
            let until = Instant::now() + SETTLES;
            while device.read().is_some_and(|v| v < FULL) && Instant::now() < until {
                std::thread::sleep(Duration::from_millis(5));
            }
        }
    }

    /// It no longer does. The volume stays where it is, the listener's again.
    fn ended(&self, device: D) {
        let mut s = self.state();
        if let Some(n) = s.sounding.get_mut(&device) {
            *n -= 1;
            if *n == 0 {
                s.sounding.remove(&device);
                s.short.remove(&device);
            }
        }
    }

    /// The volume of `device` may have changed.
    fn look(&self, device: D) {
        self.state().look(device);
    }
}

impl<D: Volume> State<D> {
    fn is_fixed(&self, device: D) -> bool {
        !self.fixed.is_empty() && device.uid().is_some_and(|u| self.fixed.contains(&u)) && device.may_be_fixed()
    }

    /// `device` to full volume, if a playback of ours sounds on it, it is to be there and isn't.
    /// True when it was asked to go there and hasn't said yet that it did.
    fn look(&mut self, device: D) -> bool {
        if !self.sounding.contains_key(&device) || !self.is_fixed(device) {
            return false;
        }
        let Some(level) = device.read() else { return false };
        if level >= FULL {
            self.short.remove(&device);
            return false;
        }
        let tries = match self.short.get(&device) {
            Some(&(at, n)) if at == level => n + 1,
            _ => 1,
        };
        self.short.insert(device, (level, tries));
        // (Refused: nothing to wait for. The next notice, or the next playback, asks again.)
        if tries > TRIES || !device.write(1.0) {
            return false;
        }
        let there = device.read().is_some_and(|v| v >= FULL);
        if there {
            self.short.remove(&device);
        }
        !there
    }
}

#[cfg(target_os = "macos")]
mod mac {
    use super::*;
    use crate::coreaudio::{Device, VolumeNotices};
    use crate::output::Transport;

    impl Volume for Device {
        fn uid(self) -> Option<String> {
            Device::uid(&self).ok()
        }
        fn may_be_fixed(self) -> bool {
            // (The tests hold whatever this Mac has, muted.)
            cfg!(test) || self.transport().is_ok_and(|t| t.can_be_bit_perfect() && t != Transport::BuiltIn)
        }
        fn read(self) -> Option<f32> {
            self.volume()
        }
        fn write(self, level: f32) -> bool {
            self.set_volume(level)
        }
    }

    fn keeper() -> &'static Keeper<Device> {
        static KEEPER: OnceLock<Keeper<Device>> = OnceLock::new();
        KEEPER.get_or_init(Keeper::new)
    }

    /// Have `device` looked at, soon, on a thread of ours. Never waits: Core Audio's own
    /// threads call it.
    pub(crate) fn look_soon(device: Device) {
        static LOOK: OnceLock<Option<Sender<Device>>> = OnceLock::new();
        let to = LOOK.get_or_init(|| {
            let (tx, rx) = channel::<Device>();
            let thread = std::thread::Builder::new().name("hifi-volume".into());
            thread.spawn(move || rx.iter().for_each(|d| keeper().look(d))).ok().map(|_| tx)
        });
        if let Some(tx) = to {
            let _ = tx.send(device);
        }
    }

    /// The outputs (uids) to be at full volume while we play on them, all of them: those not
    /// named are left where they are. One that plays now goes there at once.
    pub fn set_fixed(uids: HashSet<String>) {
        keeper().fix(uids);
    }

    pub fn is_fixed(device: Device) -> bool {
        keeper().is_fixed(device)
    }

    /// A playback on a device, for as long as this lives. While it sounds, and only then, the
    /// device is kept at full volume, if the listener wants it so.
    pub(crate) struct Playing {
        device: Device,
        sounds: Mutex<bool>,
        _notices: VolumeNotices,
    }

    impl Playing {
        /// Not sounding yet.
        pub(crate) fn on(device: Device) -> Self {
            Self { device, sounds: Mutex::new(false), _notices: VolumeNotices::of(device) }
        }

        /// Whether it sounds from now on: told before it begins to, so that the volume isn't
        /// heard moving.
        pub(crate) fn sounds(&self, now: bool) {
            let mut sounds = self.sounds.lock().unwrap_or_else(|e| e.into_inner());
            if *sounds != now {
                *sounds = now;
                if now { keeper().started(self.device) } else { keeper().ended(self.device) }
            }
        }
    }

    impl Drop for Playing {
        fn drop(&mut self) {
            self.sounds(false);
        }
    }
}

#[cfg(target_os = "macos")]
pub use mac::{is_fixed, set_fixed};
#[cfg(target_os = "macos")]
pub(crate) use mac::{Playing, look_soon};

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::{Cell, RefCell};

    thread_local! {
        static LEVEL: Cell<f32> = const { Cell::new(0.4) };
        static FIXABLE: Cell<bool> = const { Cell::new(true) };
        /// As far up as the device goes.
        static TOP: Cell<f32> = const { Cell::new(1.0) };
        static WRITTEN: RefCell<Vec<f32>> = const { RefCell::new(Vec::new()) };
    }

    #[derive(Clone, Copy, PartialEq, Eq, Hash)]
    struct Dac;
    impl Volume for Dac {
        fn uid(self) -> Option<String> {
            Some("qx13".into())
        }
        fn may_be_fixed(self) -> bool {
            FIXABLE.get()
        }
        fn read(self) -> Option<f32> {
            Some(LEVEL.get())
        }
        fn write(self, level: f32) -> bool {
            WRITTEN.with_borrow_mut(|w| w.push(level));
            LEVEL.set(level.min(TOP.get()));
            true
        }
    }

    fn written() -> usize {
        WRITTEN.with_borrow(Vec::len)
    }

    fn only(uid: &str) -> HashSet<String> {
        HashSet::from([uid.to_string()])
    }

    #[test]
    fn full_while_it_plays_and_back_there_when_moved() {
        let k = Keeper::<Dac>::new();
        k.fix(only("qx13"));
        assert!(k.is_fixed(Dac));
        // Nothing plays on it: its volume is the listener's.
        k.look(Dac);
        assert_eq!((LEVEL.get(), written()), (0.4, 0));

        k.started(Dac);
        assert_eq!(LEVEL.get(), 1.0, "before it sounds");
        // The change it made itself is no reason for another.
        k.look(Dac);
        assert_eq!(written(), 1);
        // A volume key.
        LEVEL.set(0.94);
        k.look(Dac);
        assert_eq!((LEVEL.get(), written()), (1.0, 2));

        // The next track starts before the one before it has let go.
        k.started(Dac);
        k.ended(Dac);
        LEVEL.set(0.5);
        k.look(Dac);
        assert_eq!(LEVEL.get(), 1.0);
        k.ended(Dac);
        LEVEL.set(0.5);
        k.look(Dac);
        assert_eq!(LEVEL.get(), 0.5);
    }

    #[test]
    fn other_outputs_and_one_let_go_stay_where_they_are() {
        let k = Keeper::<Dac>::new();
        k.fix(only("another"));
        k.started(Dac);
        k.look(Dac);
        assert_eq!((LEVEL.get(), written()), (0.4, 0));
        // Switched on while it plays: it goes there at once.
        k.fix(only("qx13"));
        assert_eq!(LEVEL.get(), 1.0);
        // Switched off: it stays where it is, and can be moved again.
        k.fix(HashSet::new());
        LEVEL.set(0.3);
        k.look(Dac);
        assert_eq!(LEVEL.get(), 0.3);
    }

    #[test]
    fn headphones_named_by_a_backup_are_left_alone() {
        FIXABLE.set(false);
        let k = Keeper::<Dac>::new();
        k.fix(only("qx13"));
        assert!(!k.is_fixed(Dac));
        k.started(Dac);
        k.look(Dac);
        assert_eq!((LEVEL.get(), written()), (0.4, 0));
    }

    #[test]
    fn a_device_that_stops_short_of_full_is_not_asked_forever() {
        TOP.set(0.97);
        let k = Keeper::<Dac>::new();
        k.fix(only("qx13"));
        k.started(Dac);
        for _ in 0..20 {
            k.look(Dac);
        }
        assert_eq!((LEVEL.get(), written()), (0.97, 1 + TRIES as usize));
        // Moved from there: set again.
        LEVEL.set(0.6);
        k.look(Dac);
        assert_eq!(LEVEL.get(), 0.97);
    }

    #[test]
    fn a_device_that_takes_its_time_is_held_all_the_same() {
        let k = Keeper::<Dac>::new();
        k.fix(only("qx13"));
        // The write is carried out only after the read that follows it.
        TOP.set(0.4);
        k.started(Dac);
        assert_eq!(LEVEL.get(), 0.4);
        for _ in 0..10 {
            TOP.set(1.0);
            LEVEL.set(1.0);
            k.look(Dac);
            // Turned down to the very level it was first found at.
            LEVEL.set(0.4);
            TOP.set(0.4);
            let before = written();
            k.look(Dac);
            assert_eq!(written(), before + 1);
        }
    }
}
