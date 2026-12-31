//! Outputs coming and going (a DAC plugged in, headphones pulled out), told as it happens: Mac,
//! Windows and Linux. The system says that something changed; what did is found by reading which
//! outputs are there. Nothing is polled at rest.

use std::collections::{HashMap, HashSet};
use std::sync::mpsc::{Receiver, RecvTimeoutError};
use std::time::{Duration, Instant};

use anyhow::Result;

/// An output that is back within this time didn't arrive: a computer waking up, a hub or a
/// driver starting over take their devices away for a moment. Longer than that, someone
/// plugged it in.
const BLINK: Duration = Duration::from_secs(5);
/// One plug makes several notices: the outputs are read once they have stopped for this long…
const SETTLE: Duration = Duration::from_millis(300);
/// …or, should they not stop, after this long.
const SETTLE_AT_MOST: Duration = Duration::from_secs(2);
/// Read once more this long after a change: a device may be listed before it can play.
const LOOK_AGAIN: Duration = Duration::from_millis(1500);

/// Which outputs are there, and when those that went did.
struct Tracker {
    present: HashSet<String>,
    left: HashMap<String, Instant>,
}

impl Tracker {
    fn new(present: Vec<String>) -> Self {
        Self { present: present.into_iter().collect(), left: HashMap::new() }
    }

    /// The outputs there `at` this moment (uids, in the system's order). None: nothing changed.
    /// Else the ones that arrived; empty when some only went, or came back from a [`BLINK`].
    fn look(&mut self, present: Vec<String>, at: Instant) -> Option<Vec<String>> {
        let now: HashSet<String> = present.iter().cloned().collect();
        self.left.retain(|_, since| at.duration_since(*since) < BLINK);
        if now == self.present {
            return None;
        }
        let arrived = present
            .into_iter()
            .filter(|uid| !self.present.contains(uid) && self.left.remove(uid).is_none())
            .collect();
        for gone in self.present.difference(&now) {
            self.left.insert(gone.clone(), at);
        }
        self.present = now;
        Some(arrived)
    }
}

/// Wait for a notice (no longer than `timeout`), and for those that follow it at once.
fn settled(notices: &Receiver<()>, timeout: Option<Duration>) -> Result<(), RecvTimeoutError> {
    match timeout {
        Some(t) => notices.recv_timeout(t)?,
        None => notices.recv().map_err(|_| RecvTimeoutError::Disconnected)?,
    }
    let until = Instant::now() + SETTLE_AT_MOST;
    while Instant::now() < until && notices.recv_timeout(SETTLE).is_ok() {}
    Ok(())
}

/// Follow the outputs for as long as notices can come: `read` says which are there, `tell` gets
/// the ones that arrived at every change (see [`Tracker::look`]).
fn follow(notices: &Receiver<()>, read: impl Fn() -> Result<Vec<String>>, mut tell: impl FnMut(Vec<String>)) {
    let mut tracker: Option<Tracker> = read().ok().map(Tracker::new);
    let mut again = false;
    loop {
        match settled(notices, again.then_some(LOOK_AGAIN)) {
            Ok(()) => again = true,
            Err(RecvTimeoutError::Timeout) => again = false,
            Err(RecvTimeoutError::Disconnected) => return,
        }
        // (Unreadable for a moment: the next notice, or the look after this one, tells.)
        let Ok(present) = read() else { continue };
        match &mut tracker {
            Some(t) => {
                if let Some(arrived) = t.look(present, Instant::now()) {
                    tell(arrived);
                }
            }
            None => tracker = Some(Tracker::new(present)),
        }
    }
}

/// From now until the process ends, `tell` is called (on a thread of its own) whenever an output
/// of the system's came or went, with the uids of those that were plugged in or switched on:
/// empty when some only went, or are back after a moment. Network players aren't part of it.
#[cfg(any(target_os = "macos", windows, target_os = "linux"))]
pub fn start(tell: impl FnMut(Vec<String>) + Send + 'static) -> std::io::Result<()> {
    #[cfg(target_os = "macos")]
    use crate::coreaudio as system;
    #[cfg(target_os = "linux")]
    use crate::linux_out as system;
    #[cfg(windows)]
    use crate::wasapi_out as system;

    std::thread::Builder::new().name("hifi-outputs".into()).spawn(move || {
        let (tx, notices) = std::sync::mpsc::channel();
        // (Kept on this thread, which ends with the process: dropped, the notices would stop.)
        match system::notify_outputs(tx) {
            Ok(_registered) => follow(&notices, system::present_outputs, tell),
            Err(e) => log::warn!("outputs coming and going won't be noticed: {e:#}"),
        }
    })?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn uids(list: &[&str]) -> Vec<String> {
        list.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn a_plug_arrives_and_a_pull_only_changes_the_list() {
        let t0 = Instant::now();
        let mut t = Tracker::new(uids(&["speakers"]));
        assert_eq!(t.look(uids(&["speakers"]), t0), None);
        assert_eq!(t.look(uids(&["speakers", "dac"]), t0), Some(uids(&["dac"])));
        assert_eq!(t.look(uids(&["speakers", "dac"]), t0), None);
        assert_eq!(t.look(uids(&["speakers"]), t0), Some(vec![]));
        // Plugged in again later: it arrives again.
        assert_eq!(t.look(uids(&["dac", "speakers"]), t0 + BLINK), Some(uids(&["dac"])));
    }

    #[test]
    fn back_after_a_moment_is_no_plug() {
        let t0 = Instant::now();
        let mut t = Tracker::new(uids(&["speakers", "dac"]));
        // The computer wakes up: every device starts over, and a new one is there too.
        assert_eq!(t.look(vec![], t0), Some(vec![]));
        let back = t.look(uids(&["speakers", "dac", "headphones"]), t0 + Duration::from_secs(2));
        assert_eq!(back, Some(uids(&["headphones"])));
        // Gone for good later on, it arrives as any other.
        assert_eq!(t.look(uids(&["speakers"]), t0 + Duration::from_secs(60)), Some(vec![]));
        assert_eq!(t.look(uids(&["speakers", "dac"]), t0 + Duration::from_secs(90)), Some(uids(&["dac"])));
    }

    #[test]
    fn a_burst_of_notices_is_told_once() {
        let (tx, rx) = std::sync::mpsc::channel();
        let there = std::sync::Mutex::new(uids(&["speakers"]));
        let mut told = Vec::new();
        std::thread::scope(|s| {
            s.spawn(|| {
                std::thread::sleep(Duration::from_millis(50));
                *there.lock().unwrap() = uids(&["speakers", "dac"]);
                for _ in 0..5 {
                    tx.send(()).unwrap();
                    std::thread::sleep(Duration::from_millis(20));
                }
                drop(tx);
            });
            follow(&rx, || Ok(there.lock().unwrap().clone()), |arrived| told.push(arrived));
        });
        assert_eq!(told, [uids(&["dac"])]);
    }
}
