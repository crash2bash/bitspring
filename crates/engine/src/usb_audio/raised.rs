//! The levels a DAC goes back to Android at, kept on disk while its own volume is held at full
//! level (see `fixed`): an app killed then gives nothing back, and the DAC, still powered,
//! stands at our full level when it is next found. Without this that level would be taken for
//! the DAC's own.
//!
//! Noted before the write to full level, per DAC model and feature unit, and gone once the
//! levels were given back or the DAC was unplugged. A lock of its own, a leaf: it may be used
//! under any other, as a DAC is given back wherever its last handle drops.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, MutexGuard};

use serde::{Deserialize, Serialize};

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
        // (Less than a step below: a DAC that rounds.)
        let at_full = |level: i16| i32::from(level) > i32::from(self.full) - i32::from(res.max(1));
        now.iter().any(|&(_, l)| at_full(l)).then(|| {
            now.iter()
                .map(|&(channel, l)| (channel, self.levels.iter().find(|s| s.0 == channel).map_or(l, |s| s.1.min(l))))
                .collect()
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
struct Entry {
    /// The plug-in it was put at full level in.
    usb_id: i32,
    units: Vec<Unit>,
}

#[derive(Debug, Default)]
struct State {
    file: Option<PathBuf>,
    loaded: bool,
    by_model: HashMap<String, Entry>,
}

impl State {
    fn load(&mut self) {
        if !std::mem::replace(&mut self.loaded, true)
            && let Some(m) = self.file.as_deref().and_then(crate::store::load_json)
        {
            self.by_model = m;
        }
    }

    fn write(&self) {
        if let Some(f) = &self.file
            && let Err(e) = crate::store::save_json(f, &self.by_model)
        {
            log::warn!("USB audio: can't save {}: {e}", f.display());
        }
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

    /// The part of it that is about one attached DAC.
    pub fn of(&self, usb_id: i32, model: &str) -> Keeper {
        Keeper { all: self.clone(), usb_id, model: model.to_string() }
    }

    /// DAC `usb_id` was unplugged: it powers up at a level of its own.
    pub fn unplugged(&self, usb_id: i32) {
        let mut s = self.state();
        let had = s.by_model.len();
        s.by_model.retain(|_, e| e.usb_id != usb_id);
        if s.by_model.len() != had {
            s.write();
        }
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
        self.all.state().by_model.contains_key(&self.model)
    }

    pub(super) fn get(&self, unit: u8) -> Option<Unit> {
        self.all.state().by_model.get(&self.model)?.units.iter().find(|u| u.unit == unit).cloned()
    }

    /// Note `unit`, on disk by the time this returns.
    pub(super) fn put(&self, unit: Unit) {
        let mut s = self.all.state();
        let old = s.by_model.get(&self.model);
        let mut units = old.map(|e| e.units.clone()).unwrap_or_default();
        units.retain(|u| u.unit != unit.unit);
        units.push(unit);
        let new = Entry { usb_id: self.usb_id, units };
        if old != Some(&new) {
            s.by_model.insert(self.model.clone(), new);
            s.write();
        }
    }

    pub(super) fn remove(&self, unit: u8) {
        let mut s = self.all.state();
        let Some(e) = s.by_model.get_mut(&self.model) else { return };
        let had = e.units.len();
        e.units.retain(|u| u.unit != unit);
        let left = e.units.len();
        if left == 0 {
            s.by_model.remove(&self.model);
        }
        if left != had {
            s.write();
        }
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

    #[test]
    fn it_outlives_the_app() {
        let dir = std::env::temp_dir().join(format!("hifi-raised-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let open = || {
            let r = Raised::default();
            r.set_file(dir.join("usb-raised.json"));
            r
        };
        let (a, b) = (open().of(7, "a:1"), open().of(8, "b:1"));
        assert!(!a.any());
        a.put(unit(&[(0, -256)]));
        assert_eq!(open().of(9, "a:1").get(2), Some(unit(&[(0, -256)])));
        assert!(!open().of(7, "b:1").any() && open().of(7, "a:1").get(3).is_none());
        // Another DAC unplugged; then this one.
        open().unplugged(8);
        assert!(open().of(7, "a:1").any());
        open().unplugged(7);
        assert!(!open().of(7, "a:1").any());
        // Given back.
        b.put(unit(&[(0, 0)]));
        b.remove(3);
        assert!(open().of(8, "b:1").any());
        b.remove(2);
        assert!(!open().of(8, "b:1").any());
        let _ = std::fs::remove_dir_all(&dir);
    }
}
