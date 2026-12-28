//! The levels a DAC goes back to Android at, kept on disk while its own volume is held at full
//! level (see `fixed`): an app killed then gives nothing back, and the DAC, still powered,
//! stands at our full level when it is next found. Without this that level would be taken for
//! the DAC's own.
//!
//! Noted before the write to full level, per DAC model and feature unit, and gone once the
//! levels were given back, or the DAC is found standing anywhere else. Not as it is unplugged:
//! one with a battery of its own keeps our full level through that. A model has one record at
//! most, so they don't pile up. Its lock is a leaf: it may be used under any other, as a DAC is
//! given back wherever its last handle drops.

use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::{Arc, Mutex, MutexGuard};

use serde::{Deserialize, Serialize};

use super::volume::at_full;

/// One feature unit put at full level.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(super) struct Unit {
    pub unit: u8,
    /// The level it was put at, on every channel.
    pub full: i16,
    /// (channel, level) before we first changed it.
    pub levels: Vec<(u8, i16)>,
}

impl Unit {
    /// Where the unit really belongs, found standing at `now` (in steps of `res`): None when no
    /// channel is at our full level any more (powered up afresh, or turned since), so this says
    /// nothing about it. With one that is (the kill may have come between two channels), no
    /// channel is louder than it was, nor than it stands.
    pub fn before(&self, now: &[(u8, i16)], res: i16) -> Option<Vec<(u8, i16)>> {
        now.iter().any(|&(_, l)| at_full(l, self.full, res)).then(|| {
            now.iter()
                .map(|&(channel, l)| (channel, self.levels.iter().find(|s| s.0 == channel).map_or(l, |s| s.1.min(l))))
                .collect()
        })
    }
}

/// Every channel at the lower of what `a` and `b` have for it.
fn lower(a: &Unit, b: &Unit) -> Unit {
    let mut u = a.clone();
    u.full = u.full.min(b.full);
    for &(channel, l) in &b.levels {
        match u.levels.iter_mut().find(|x| x.0 == channel) {
            Some(x) => x.1 = x.1.min(l),
            None => u.levels.push((channel, l)),
        }
    }
    u
}

/// `more`, of one more DAC, to those left at full level.
fn leave(left: &mut Vec<(Unit, u32)>, more: &[Unit]) {
    for m in more {
        match left.iter_mut().find(|(u, _)| u.unit == m.unit) {
            Some((u, dacs)) => {
                *u = lower(u, m);
                *dacs += 1;
            }
            None => left.push((m.clone(), 1)),
        }
    }
}

/// What is noted of a DAC model. A DAC goes by its USB id only while it stays plugged in and the
/// app runs: replugged it has another, and after a restart of the phone its id may be another
/// DAC's. So `held` is not on disk; what is there is for whichever DAC of the model is found at
/// full level.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
struct Record {
    /// Two DACs of the model were attached at once: one found elsewhere than at full level may
    /// not be the one this is about, so it doesn't end `left`.
    twins: bool,
    /// Left at full level by a run that was killed, or unplugged at it, and how many DACs were;
    /// of several, the lower levels.
    left: Vec<(Unit, u32)>,
    /// Held at full level now, by USB id.
    held: Vec<(i32, Vec<Unit>)>,
}

/// [`Record`] on disk: all of it is `left` for the next run.
#[derive(Debug, Serialize, Deserialize)]
struct Saved {
    #[serde(default)]
    twins: bool,
    units: Vec<(Unit, u32)>,
}

impl Record {
    fn saved(&self) -> Saved {
        let mut units = self.left.clone();
        self.held.iter().for_each(|(_, h)| leave(&mut units, h));
        Saved { twins: self.twins, units }
    }

    fn is_empty(&self) -> bool {
        self.left.is_empty() && self.held.is_empty()
    }
}

#[derive(Debug, Default)]
struct State {
    file: Option<PathBuf>,
    loaded: bool,
    by_model: HashMap<String, Record>,
    /// Models two DACs of were attached at once in this run (see [`Record::twins`]).
    twins: HashSet<String>,
}

impl State {
    fn load(&mut self) {
        if !std::mem::replace(&mut self.loaded, true)
            && let Some(m) = self.file.as_deref().and_then(crate::store::load_json::<HashMap<String, Saved>>)
        {
            self.by_model = m.into_iter().map(|(k, s)| (k, Record { twins: s.twins, left: s.units, held: Vec::new() })).collect();
        }
    }

    fn write(&self) -> bool {
        let Some(f) = &self.file else { return true };
        let all: HashMap<&String, Saved> = self.by_model.iter().map(|(k, r)| (k, r.saved())).collect();
        let saved = crate::store::save_json(f, &all);
        if let Err(e) = &saved {
            log::warn!("USB audio: can't save {}: {e}", f.display());
        }
        saved.is_ok()
    }
}

/// The DACs at full level, by model.
#[derive(Debug, Clone, Default)]
pub struct Raised(Arc<Mutex<State>>);

impl Raised {
    fn state(&self) -> MutexGuard<'_, State> {
        let mut s = self.0.lock().unwrap_or_else(|p| p.into_inner());
        s.load();
        s
    }

    /// Keep them in `file` (read at the first look); until then only while the app runs.
    pub fn set_file(&self, file: PathBuf) {
        let mut s = self.0.lock().unwrap_or_else(|p| p.into_inner());
        s.file = Some(file);
        s.loaded = false;
    }

    /// The DACs attached now, (USB id, model).
    pub fn attached(&self, dacs: &[(i32, String)]) {
        let mut s = self.state();
        let s = &mut *s;
        s.twins.extend(dacs.iter().filter(|d| dacs.iter().any(|o| o.1 == d.1 && o.0 != d.0)).map(|d| d.1.clone()));
        let mut changed = false;
        for (model, r) in s.by_model.iter_mut() {
            let ids: Vec<i32> = dacs.iter().filter(|d| d.1 == *model).map(|d| d.0).collect();
            // (Unplugged at full level: whichever DAC of the model comes back at it.)
            let (held, gone): (Vec<_>, Vec<_>) = std::mem::take(&mut r.held).into_iter().partition(|h| ids.contains(&h.0));
            r.held = held;
            gone.iter().for_each(|(_, units)| leave(&mut r.left, units));
            if s.twins.contains(model) && !r.twins {
                r.twins = true;
                changed = true;
            }
        }
        if changed {
            s.write();
        }
    }

    /// The part of it that is about DAC `usb_id`, one of those `attached` (as
    /// [`Raised::attached`] takes them).
    pub fn of(&self, usb_id: i32, model: &str, attached: &[(i32, String)]) -> Keeper {
        self.attached(attached);
        Keeper { all: self.clone(), usb_id, model: model.to_string() }
    }
}

/// [`Raised`] for one attached DAC.
#[derive(Debug, Clone)]
pub struct Keeper {
    all: Raised,
    usb_id: i32,
    model: String,
}

impl Keeper {
    /// Any unit of it was left at full level, as far as we know.
    pub fn any(&self) -> bool {
        self.all.state().by_model.get(&self.model).is_some_and(|r| !r.left.is_empty() || r.held.iter().any(|h| h.0 == self.usb_id))
    }

    pub(super) fn get(&self, unit: u8) -> Option<Unit> {
        let s = self.all.state();
        let r = s.by_model.get(&self.model)?;
        let own = r.held.iter().find(|h| h.0 == self.usb_id).and_then(|h| h.1.iter().find(|u| u.unit == unit));
        own.or_else(|| r.left.iter().map(|l| &l.0).find(|u| u.unit == unit)).cloned()
    }

    /// Note `unit`: true once it is on disk. If it can't be, nothing is noted.
    #[must_use]
    pub(super) fn put(&self, unit: Unit) -> bool {
        self.change(|r| self.hold(r, unit))
    }

    fn hold(&self, r: &mut Record, unit: Unit) {
        match r.held.iter_mut().find(|h| h.0 == self.usb_id) {
            Some((_, units)) => {
                units.retain(|u| u.unit != unit.unit);
                units.push(unit);
            }
            None => r.held.push((self.usb_id, vec![unit])),
        }
    }

    /// This DAC was found left at full level: what is noted is its own from here on, at the
    /// levels in `unit`, and one fewer is still to come back.
    pub(super) fn claim(&self, unit: Unit) {
        self.change(|r| {
            let own = r.held.iter().any(|h| h.0 == self.usb_id && h.1.iter().any(|u| u.unit == unit.unit));
            if !own {
                let twins = r.twins;
                r.left.retain_mut(|(u, dacs)| {
                    let this = u.unit == unit.unit;
                    *dacs = dacs.saturating_sub(u32::from(this));
                    !this || (twins && *dacs > 0)
                });
            }
            self.hold(r, unit);
        });
    }

    /// `unit` was given back at its levels, or stands anywhere else than at full level.
    pub(super) fn remove(&self, unit: u8) {
        // (One that can't be saved stays noted: no harm, while the DAC isn't at full level.)
        self.change(|r| {
            for h in r.held.iter_mut().filter(|h| h.0 == self.usb_id) {
                h.1.retain(|u| u.unit != unit);
            }
            r.held.retain(|h| !h.1.is_empty());
            if !r.twins {
                r.left.retain(|(u, _)| u.unit != unit);
            }
        });
    }

    /// Change the model's record, on disk as well: false, and as it was, if that fails.
    fn change(&self, f: impl FnOnce(&mut Record)) -> bool {
        let mut s = self.all.state();
        let old = s.by_model.get(&self.model).cloned();
        let mut new = old.clone().unwrap_or_default();
        new.twins |= s.twins.contains(&self.model);
        f(&mut new);
        if old.as_ref().is_some_and(|o| *o == new) || (old.is_none() && new.is_empty()) {
            return true;
        }
        let set = |s: &mut State, r: Option<Record>| match r.filter(|r| !r.is_empty()) {
            Some(r) => s.by_model.insert(self.model.clone(), r),
            None => s.by_model.remove(&self.model),
        };
        set(&mut s, Some(new));
        let saved = s.write();
        if !saved {
            set(&mut s, old);
        }
        saved
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn unit(levels: &[(u8, i16)]) -> Unit {
        Unit { unit: 2, full: 2048, levels: levels.to_vec() }
    }

    #[test]
    fn only_a_dac_still_at_full_level_goes_back() {
        let u = unit(&[(1, 0), (2, -256)]);
        assert_eq!(u.before(&[(1, 2048), (2, 2048)], 256), Some(vec![(1, 0), (2, -256)]));
        // Rounded by the DAC to less than a step below.
        assert_eq!(u.before(&[(1, 2000), (2, 2000)], 256), Some(vec![(1, 0), (2, -256)]));
        // Powered up afresh, or turned: also by one step, up or down from where it was.
        for now in [0, 1792, -5120] {
            assert_eq!(u.before(&[(1, now), (2, now)], 256), None, "{now}");
        }
        // A step the DAC doesn't tell.
        assert_eq!(u.before(&[(1, 2047), (2, 2047)], 0), None);
    }

    #[test]
    fn in_doubt_the_lower_level() {
        let u = unit(&[(1, 0), (2, -256)]);
        // Killed between the two channels: the second is where it was.
        assert_eq!(u.before(&[(1, 2048), (2, -256)], 1), Some(vec![(1, 0), (2, -256)]));
        assert_eq!(u.before(&[(1, 2048), (2, 1024)], 1), Some(vec![(1, 0), (2, -256)]));
        assert_eq!(u.before(&[(1, 2048), (2, -5120)], 1), Some(vec![(1, 0), (2, -5120)]));
    }

    fn m(ids: &[i32]) -> Vec<(i32, String)> {
        ids.iter().map(|&id| (id, "m".to_string())).collect()
    }

    #[test]
    fn it_outlives_the_app() {
        let dir = std::env::temp_dir().join(format!("hifi-raised-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let open = || {
            let r = Raised::default();
            r.set_file(dir.join("usb-raised.json"));
            r
        };
        let a = open().of(7, "m", &m(&[7]));
        assert!(!a.any());
        assert!(a.put(unit(&[(0, -256)])));
        // (Its id is another DAC's by now, or its own is new: after a restart of the phone.)
        for id in [7, 9] {
            assert_eq!(open().of(id, "m", &[(7, "other".into()), (9, "m".into())]).get(2), Some(unit(&[(0, -256)])));
        }
        assert!(!open().of(7, "other", &[(7, "other".into())]).any() && open().of(7, "m", &m(&[7])).get(3).is_none());
        // Given back.
        let a = open().of(9, "m", &m(&[9]));
        a.remove(3);
        assert!(open().of(9, "m", &m(&[9])).any());
        a.remove(2);
        assert!(!open().of(9, "m", &m(&[9])).any());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn unplugged_at_full_level_it_is_still_noted() {
        let r = Raised::default();
        // Time and again: one record all the while.
        for id in 7..12 {
            let k = r.of(id, "m", &m(&[id]));
            assert_eq!(k.any(), id > 7);
            assert!(k.put(unit(&[(0, -256)])));
            r.attached(&[]);
        }
        let s = r.state();
        assert_eq!((s.by_model.len(), s.by_model["m"].left.len(), s.by_model["m"].held.len()), (1, 1, 0));
        drop(s);
        // Back at a level of its own: that ends it.
        r.of(12, "m", &m(&[12])).remove(2);
        assert!(r.state().by_model.is_empty());
    }

    #[test]
    fn two_of_one_model_each_have_their_own() {
        let r = Raised::default();
        let (a, b) = (r.of(7, "m", &m(&[7, 8])), r.of(8, "m", &m(&[7, 8])));
        assert!(a.put(unit(&[(0, -256)])));
        assert!(!b.any());
        b.remove(2);
        assert!(a.any());
        assert!(b.put(unit(&[(0, -512)])));
        assert_eq!((a.get(2), b.get(2)), (Some(unit(&[(0, -256)])), Some(unit(&[(0, -512)]))));
        a.remove(2);
        assert!(!a.any() && b.any());
        b.remove(2);
        assert!(r.state().by_model.is_empty(), "both given back");
    }

    #[test]
    fn one_of_two_unplugged_the_other_doesnt_end_its_record() {
        // Attached together as it was opened; or the other came later, and was only listed.
        for later in [false, true] {
            let r = Raised::default();
            let a = r.of(7, "m", &m(if later { &[7] } else { &[7, 8] }));
            assert!(a.put(unit(&[(0, -256)])));
            r.attached(&m(&[7, 8]));
            // The one that stays is opened, and stands at a level of its own.
            let b = r.of(8, "m", &m(&[8]));
            b.remove(2);
            assert!(b.put(unit(&[(0, 0)])));
            b.remove(2);
            assert_eq!(r.of(9, "m", &m(&[8, 9])).get(2), Some(unit(&[(0, -256)])));
            // Both unplugged at full level, there is no telling them apart: the lower.
            assert!(b.put(unit(&[(0, -1024)])));
            let c = r.of(10, "m", &m(&[10]));
            assert_eq!(c.get(2), Some(unit(&[(0, -1024)])));
            // One back at full level and given back: the other is still to come. Then it ends.
            c.claim(unit(&[(0, -1024)]));
            c.claim(unit(&[(0, -1024)]));
            c.remove(2);
            let d = r.of(11, "m", &m(&[10, 11]));
            assert!(d.any());
            d.claim(unit(&[(0, -1024)]));
            assert!(!c.any());
            d.remove(2);
            assert!(r.state().by_model.is_empty());
        }
    }

    #[test]
    fn another_seen_before_anything_is_noted_counts() {
        let r = Raised::default();
        let a = r.of(7, "m", &m(&[7]));
        r.attached(&m(&[7, 8]));
        r.attached(&m(&[7]));
        assert!(a.put(unit(&[(0, -256)])));
        r.of(9, "m", &m(&[9])).remove(2);
        assert!(r.of(10, "m", &m(&[10])).any());
    }

    #[test]
    fn what_cant_be_saved_isnt_noted() {
        // (A file where the folder should be.)
        let file = std::env::temp_dir().join(format!("hifi-raised-file-{}", std::process::id()));
        std::fs::write(&file, b"").unwrap();
        let r = Raised::default();
        r.set_file(file.join("usb-raised.json"));
        let k = r.of(7, "m", &m(&[7]));
        assert!(!k.put(unit(&[(0, 0)])));
        assert!(!k.put(unit(&[(0, 0)])), "tried again, not taken for saved");
        assert!(!k.any());
        let _ = std::fs::remove_file(&file);
    }
}
