//! USB DACs the listener wants at full volume (a DAC with a volume control of its own, which the
//! phone's shouldn't turn down as well): which ones, the DACs whose own volume (see
//! [`super::volume`]) is at 100 % for it, and the levels they go back to once let go.
//!
//! Nothing but our driver moves the volume of a DAC it holds, so there is nobody to watch, as
//! there is on a Mac (`crate::fixed_volume`): full level is set as a stream starts, or as the
//! listener asks for it while one plays, and every other way to the volume asks here first.
//! The caller keeps the one [`Fixed`] under a lock, held over each decision and the write that
//! follows it: once a DAC is let go, no write to full level is still on its way.
//!
//! The level the listener last set for the DAC model (`listing::Memory`) is never written here:
//! it is the one to go back to.

use std::collections::HashSet;

use super::UsbAudioError;
use super::volume::{Scale, VolumeControl, at_full};

/// A DAC's own volume, as this module needs it.
pub trait Own: Clone {
    fn control(&self) -> &VolumeControl;
    fn scale(&self) -> Scale;
    /// Every channel's level now.
    fn raws(&self) -> Result<Vec<i16>, UsbAudioError>;
    fn set_raws(&self, raws: &[i16]) -> Result<(), UsbAudioError>;
    /// See [`super::Volume::held_at_full`].
    fn held_at_full(&self) -> Option<Vec<i16>>;
    /// Before a write to full level: see [`super::Volume::note_found`].
    fn note_found(&self) -> bool;
}

impl<T: super::Transport> Own for super::Volume<T> {
    fn control(&self) -> &VolumeControl {
        super::Volume::control(self)
    }
    fn scale(&self) -> Scale {
        super::Volume::scale(self)
    }
    fn raws(&self) -> Result<Vec<i16>, UsbAudioError> {
        super::Volume::raws(self)
    }
    fn set_raws(&self, raws: &[i16]) -> Result<(), UsbAudioError> {
        super::Volume::set_raws(self, raws)
    }
    fn held_at_full(&self) -> Option<Vec<i16>> {
        super::Volume::held_at_full(self)
    }
    fn note_found(&self) -> bool {
        super::Volume::note_found(self)
    }
}

/// Which attached DAC a volume is on.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Dac {
    pub usb_id: i32,
    /// The output's name, as its settings are kept under.
    pub name: String,
    /// `UsbEntry::model_key`: what its remembered level is kept under.
    pub model: String,
}

impl Dac {
    /// What the listener's yes to full volume is kept under: the name and the model, both. A name
    /// alone won't do: many a DAC calls itself "USB Audio", and one with no volume control of its
    /// own is at its loudest there. (A model has no `@` in it, whatever is in the name.)
    pub fn id(&self) -> String {
        format!("{}@{}", self.name.trim(), self.model)
    }
}

/// A volume control put at full level.
struct Held<V> {
    dac: Dac,
    volume: V,
    /// Its levels, channel by channel, before it was.
    back: Vec<i16>,
    /// Let go under a listening check's cap (percent), but not down yet.
    capped: Option<u32>,
}

/// A control let go under a listening check, and the levels it goes back to once that is over.
pub struct Pending {
    pub dac: Dac,
    pub control: VolumeControl,
    pub scale: Scale,
    pub levels: Vec<i16>,
}

pub struct Fixed<V> {
    /// [`Dac::id`] of each the listener said yes for.
    wanted: HashSet<String>,
    held: Vec<Held<V>>,
}

impl<V> Default for Fixed<V> {
    fn default() -> Self {
        Self { wanted: HashSet::new(), held: Vec::new() }
    }
}

impl<V: Own> Fixed<V> {
    /// The listener wants this DAC at full volume.
    pub fn wants(&self, dac: &Dac) -> bool {
        self.wanted.contains(&dac.id())
    }

    /// These DACs ([`Dac::id`]) from now on, and no others. The ones no longer among them go
    /// back at once, also between two playbacks (see [`Fixed::settle`]).
    pub fn set(&mut self, wanted: HashSet<String>, remembered: impl Fn(&str) -> Option<u32>, cap: impl Fn(&str) -> Option<u32>) -> Vec<Pending> {
        self.wanted = wanted;
        self.settle(remembered, cap)
    }

    /// The DACs at full level that aren't to be there go back: to the level the listener last set for the model
    /// (`remembered`, in percent), else to where they stood before. Under a listening check
    /// (`cap`, in percent) only what is louder than its cap comes down: the rest is the check's,
    /// which puts them back as it ends (what it is to put back is the answer). One that refuses is asked again the next time (before
    /// the next stream starts, at the latest): its levels aren't forgotten.
    #[must_use]
    pub fn settle(&mut self, remembered: impl Fn(&str) -> Option<u32>, cap: impl Fn(&str) -> Option<u32>) -> Vec<Pending> {
        let mut pending = Vec::new();
        let (stay, go): (Vec<_>, Vec<_>) = std::mem::take(&mut self.held).into_iter().partition(|h| self.wanted.contains(&h.dac.id()));
        self.held = stay;
        for mut h in go {
            let scale = h.volume.scale();
            let mut levels = match remembered(&h.dac.model) {
                Some(p) => vec![scale.raw(p); h.back.len()],
                None => h.back.clone(),
            };
            let after = levels.clone();
            let cap = cap(&h.dac.model);
            if let Some(c) = cap {
                // (Not written blind: a channel turned down further would come up.)
                let now = match h.volume.raws() {
                    Ok(now) => now,
                    Err(UsbAudioError::DeviceGone) => continue,
                    Err(e) => {
                        log::warn!("USB direct: reading {}'s own volume: {e}; it goes back later", h.dac.name);
                        h.capped = Some(c);
                        self.held.push(h);
                        continue;
                    }
                };
                for (l, now) in levels.iter_mut().zip(now) {
                    *l = if now <= scale.raw(c) { now } else { (*l).min(scale.raw(c)) };
                }
            } else if let Some(c) = h.capped {
                // The check it was let go under is over: a channel turned down below its cap
                // meanwhile stays there. (Not told: no louder than the check had it.)
                let ceiling = scale.raw(c);
                match h.volume.raws() {
                    Ok(now) => levels.iter_mut().zip(now).filter(|(_, now)| *now < ceiling).for_each(|(l, now)| *l = (*l).min(now)),
                    Err(UsbAudioError::DeviceGone) => continue,
                    Err(_) => levels.iter_mut().for_each(|l| *l = (*l).min(ceiling)),
                }
            }
            match h.volume.set_raws(&levels) {
                Ok(()) => {
                    log::info!("USB direct: {}: full volume no longer: its own volume at {} %", h.dac.name, percent(scale, &levels));
                    if cap.is_some() {
                        pending.push(Pending { control: h.volume.control().clone(), dac: h.dac, scale, levels: after });
                    }
                }
                // (Given back to Android, or unplugged: its levels went back with it.)
                Err(UsbAudioError::DeviceGone) => {}
                Err(e) => {
                    log::warn!("USB direct: turning {}'s own volume down from full level: {e}", h.dac.name);
                    self.held.push(h);
                }
            }
        }
        pending
    }

    /// `volume` to full level, where it isn't there yet. `before`: the levels to go back to, when
    /// they aren't the ones it stands at. False when the DAC doesn't take it: then it is as it
    /// was, and not held (where it won't go back either, its levels are kept for later: a channel
    /// may stand at full level).
    pub fn hold(&mut self, dac: &Dac, volume: &V, before: Option<Vec<i16>>) -> bool {
        // (Levels that can't be read can't be put back: such a one is left alone.)
        let now = match volume.raws() {
            Ok(now) => now,
            Err(e) => {
                log::warn!("USB direct: reading {}'s own volume: {e}; not set to full level", dac.name);
                return false;
            }
        };
        let at = self.held.iter().position(|h| h.dac.usb_id == dac.usb_id && h.volume.control() == volume.control());
        let full = vec![volume.scale().raw(100); now.len()];
        if now != full && !volume.note_found() {
            log::warn!("USB direct: {}'s own levels can't be saved, and a kill would leave it at full level: not set to it", dac.name);
            return false;
        }
        // (A channel at full level already that wouldn't go down after a kill: that isn't its own.)
        let found = volume.held_at_full().filter(|f| f.len() == now.len()).unwrap_or_else(|| now.clone());
        let own = || (0..now.len()).map(|i| if at_full(now[i], full[i], volume.scale().res) { found[i].min(now[i]) } else { now[i] }).collect();
        let back = match at {
            Some(i) => self.held.remove(i).back,
            None => before.filter(|b| b.len() == now.len()).unwrap_or_else(own),
        };
        if now != full
            && let Err(e) = volume.set_raws(&full)
        {
            log::warn!("USB direct: setting {}'s own volume to full level: {e}", dac.name);
            if volume.set_raws(&back).is_err() {
                self.held.push(Held { dac: dac.clone(), volume: volume.clone(), back, capped: None });
            }
            return false;
        }
        self.held.push(Held { dac: dac.clone(), volume: volume.clone(), back, capped: None });
        true
    }

    /// The levels `control` of DAC `usb_id` stood at before it was put at full level, if it was.
    pub fn back(&self, usb_id: i32, control: &VolumeControl) -> Option<&[i16]> {
        self.held.iter().find(|h| h.dac.usb_id == usb_id && h.volume.control() == control).map(|h| h.back.as_slice())
    }

    /// DAC `usb_id` went back to Android (with the levels it had) or was unplugged.
    pub fn forget(&mut self, usb_id: i32) {
        self.held.retain(|h| h.dac.usb_id != usb_id);
    }
}

fn percent(scale: Scale, levels: &[i16]) -> u32 {
    scale.percent(levels.iter().copied().max().unwrap_or(scale.min))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::cell::RefCell;
    use std::rc::Rc;

    /// 1 dB steps from −60 dB to 0.
    fn scale() -> Scale {
        Scale::new(-60 * 256, 0, 256).unwrap()
    }

    #[derive(Default)]
    struct State {
        levels: Vec<i16>,
        written: Vec<Vec<i16>>,
        refuses: bool,
        /// Refuses the second channel, once the first is set.
        half: bool,
        /// Doesn't tell its levels.
        mum: bool,
        gone: bool,
        /// The levels it is to be given back at, where they aren't the ones it stands at.
        found: Option<Vec<i16>>,
        /// They can't be saved.
        full_disk: bool,
        /// How many writes there had been when they were noted last.
        noted: usize,
    }

    #[derive(Clone)]
    struct Fake(Rc<RefCell<State>>, VolumeControl);

    impl Fake {
        fn at(unit: u8, levels: &[i16]) -> Self {
            let channels = if levels.len() == 1 { vec![0] } else { vec![1, 2] };
            Self(Rc::new(RefCell::new(State { levels: levels.to_vec(), ..Default::default() })), VolumeControl { unit, channels })
        }
        fn levels(&self) -> Vec<i16> {
            self.0.borrow().levels.clone()
        }
        fn writes(&self) -> usize {
            self.0.borrow().written.len()
        }
    }

    impl Own for Fake {
        fn control(&self) -> &VolumeControl {
            &self.1
        }
        fn scale(&self) -> Scale {
            scale()
        }
        fn raws(&self) -> Result<Vec<i16>, UsbAudioError> {
            let s = self.0.borrow();
            match (s.gone, s.mum) {
                (true, _) => Err(UsbAudioError::DeviceGone),
                (_, true) => Err(UsbAudioError::Io { op: "volume", errno: 32 }),
                _ => Ok(s.levels.clone()),
            }
        }
        fn set_raws(&self, raws: &[i16]) -> Result<(), UsbAudioError> {
            let mut s = self.0.borrow_mut();
            if s.gone {
                return Err(UsbAudioError::DeviceGone);
            }
            s.written.push(raws.to_vec());
            if s.refuses {
                return Err(UsbAudioError::Io { op: "volume", errno: 32 });
            }
            if s.half {
                s.levels[0] = raws[0];
                return Err(UsbAudioError::Io { op: "volume", errno: 32 });
            }
            s.levels = raws.to_vec();
            Ok(())
        }
        fn held_at_full(&self) -> Option<Vec<i16>> {
            self.0.borrow().found.clone()
        }
        fn note_found(&self) -> bool {
            let mut s = self.0.borrow_mut();
            s.noted = s.written.len();
            !s.full_disk
        }
    }

    fn qx13() -> Dac {
        Dac { usb_id: 7, name: "QX13".into(), model: "2972:0101:1.00".into() }
    }

    const QX13: &str = "QX13@2972:0101:1.00";

    fn only(id: &str) -> HashSet<String> {
        HashSet::from([id.to_string()])
    }

    fn fixed() -> Fixed<Fake> {
        let mut f = Fixed::default();
        f.set(only(QX13), |_| None, |_| None);
        f
    }

    /// The levels a listening check is to put back.
    fn off(f: &mut Fixed<Fake>, remembered: Option<u32>, cap: Option<u32>) -> Vec<Vec<i16>> {
        let pending = f.set(HashSet::new(), |m| remembered.filter(|_| m == "2972:0101:1.00"), |m| cap.filter(|_| m == "2972:0101:1.00"));
        pending.into_iter().map(|p| p.levels).collect()
    }

    #[test]
    fn the_yes_is_for_the_name_and_the_model() {
        let f = fixed();
        assert!(f.wants(&qx13()));
        // Plugged in again (another id); the name as Android gives it, with a stray space.
        assert!(f.wants(&Dac { usb_id: 9, name: " QX13 ".into(), ..qx13() }));
        assert!(!f.wants(&Dac { model: "0d8c:0014:1.00".into(), ..qx13() }), "another DAC of that name");
        assert!(!f.wants(&Dac { name: "USB Audio".into(), ..qx13() }));
        // An entry with no model is no yes for any DAC.
        let mut f: Fixed<Fake> = Fixed::default();
        f.set(HashSet::from(["QX13".into(), "QX13@".into(), "".into(), "@".into()]), |_| None, |_| None);
        assert!(!f.wants(&qx13()));
    }

    #[test]
    fn two_dacs_of_one_name_each_have_their_own() {
        let dongle = Dac { usb_id: 8, name: "USB Audio".into(), model: "0d8c:0014:1.00".into() };
        let desk = Dac { usb_id: 7, model: "2972:0101:1.00".into(), ..dongle.clone() };
        let mut f = Fixed::default();
        f.set(HashSet::from([dongle.id(), desk.id()]), |_| None, |_| None);
        let (a, b) = (Fake::at(2, &[-30 * 256]), Fake::at(2, &[-20 * 256]));
        assert!(f.hold(&dongle, &a, None) && f.hold(&desk, &b, None));
        // Off for one: the other stays.
        f.set(only(&desk.id()), |_| None, |_| None);
        assert!(!f.wants(&dongle) && f.wants(&desk));
        assert_eq!((a.levels(), b.levels()), (vec![-30 * 256], vec![0]));
    }

    #[test]
    fn full_once_and_back_to_the_level_last_set() {
        let mut f = fixed();
        let v = Fake::at(2, &[-30 * 256]);
        assert!(f.hold(&qx13(), &v, None));
        assert_eq!(v.levels(), [0]);
        // The next track's stream: there already, nothing to write.
        assert!(f.hold(&qx13(), &v, None));
        assert_eq!(v.writes(), 1);
        // The level the listener last set, not where the DAC was found.
        off(&mut f, Some(40), None);
        assert_eq!(v.levels(), [scale().raw(40)]);
        assert!(f.back(7, v.control()).is_none());
        // Let go once: a later change of the list doesn't touch it.
        off(&mut f, Some(90), None);
        assert_eq!(v.writes(), 2);
    }

    #[test]
    fn with_no_level_ever_set_it_goes_back_to_where_it_stood() {
        let mut f = fixed();
        // (Channels apart: each to its own.)
        let v = Fake::at(2, &[-30 * 256, -24 * 256]);
        assert!(f.hold(&qx13(), &v, None));
        assert!(f.hold(&qx13(), &v, None));
        assert_eq!(f.back(7, v.control()), Some(&[-30 * 256, -24 * 256][..]));
        off(&mut f, None, None);
        assert_eq!(v.levels(), [-30 * 256, -24 * 256]);
        // Levels a listening check found it at count, not where the check left it.
        f.set(only(QX13), |_| None, |_| None);
        assert!(f.hold(&qx13(), &v, Some(vec![-10 * 256, -10 * 256])));
        off(&mut f, None, None);
        assert_eq!(v.levels(), [-10 * 256, -10 * 256]);
    }

    #[test]
    fn its_levels_are_noted_before_it_goes_to_full() {
        let mut f = fixed();
        let v = Fake::at(2, &[-30 * 256]);
        v.0.borrow_mut().noted = 9;
        assert!(f.hold(&qx13(), &v, None));
        assert_eq!((v.0.borrow().noted, v.writes()), (0, 1));
        // At full level already, where a killed run left it and it wouldn't go down: back to
        // what was noted then.
        let mut f = fixed();
        for (now, back) in [([0, 0], [-30 * 256, -20 * 256]), ([0, -40 * 256], [-30 * 256, -40 * 256]), ([-100, -100], [-30 * 256, -20 * 256])] {
            let _ = f.set(only(QX13), |_| None, |_| None);
            let v = Fake::at(2, &now);
            v.0.borrow_mut().found = Some(vec![-30 * 256, -20 * 256]);
            assert!(f.hold(&qx13(), &v, None));
            off(&mut f, None, None);
            assert_eq!(v.levels(), back);
        }
        // They can't be: it stays where it is, and isn't held.
        let mut f = fixed();
        let v = Fake::at(2, &[-30 * 256]);
        v.0.borrow_mut().full_disk = true;
        assert!(!f.hold(&qx13(), &v, None));
        assert_eq!((v.levels(), v.writes()), (vec![-30 * 256], 0));
    }

    #[test]
    fn another_dac_let_go_leaves_this_one() {
        let mut f = Fixed::default();
        f.set(HashSet::from([QX13.into(), "FiiO Q7@2972:0047:1.04".into()]), |_| None, |_| None);
        let v = Fake::at(2, &[-30 * 256]);
        assert!(f.hold(&qx13(), &v, None));
        f.set(only(QX13), |_| Some(10), |_| None);
        assert_eq!((v.levels(), v.writes()), (vec![0], 1));
    }

    #[test]
    fn let_go_under_a_listening_check_it_stays_under_the_cap() {
        // At full level still: the check's own stream hasn't started.
        let mut f = fixed();
        let v = Fake::at(2, &[-30 * 256]);
        assert!(f.hold(&qx13(), &v, None));
        // (And the check puts back the level last set, or found, not its own cap.)
        assert_eq!(off(&mut f, Some(80), Some(25)), [[scale().raw(80)]]);
        assert_eq!(v.levels(), [scale().raw(25)]);
        let w = Fake::at(2, &[-6 * 256]);
        let mut f = fixed();
        assert!(f.hold(&qx13(), &w, None));
        assert_eq!(off(&mut f, None, Some(25)), [[-6 * 256]]);
        // Under the cap already, where the check or the listener put it: it stays there.
        for (under, remembered) in [(-55 * 256, 80), (scale().raw(25), 10)] {
            let mut f = fixed();
            assert!(f.hold(&qx13(), &v, None));
            v.set_raws(&[under]).unwrap();
            off(&mut f, Some(remembered), Some(25));
            assert_eq!(v.levels(), [under]);
        }
    }

    #[test]
    fn under_a_check_nothing_is_written_blind() {
        let mut f = fixed();
        let v = Fake::at(2, &[-30 * 256, -30 * 256]);
        assert!(f.hold(&qx13(), &v, None));
        // One channel turned down during the check, and the DAC doesn't tell for a moment.
        v.set_raws(&[scale().raw(25), -60 * 256]).unwrap();
        v.0.borrow_mut().mum = true;
        assert!(off(&mut f, Some(80), Some(25)).is_empty());
        assert_eq!(v.levels(), [scale().raw(25), -60 * 256]);
        // The check over, it goes back as any other, but for the channel turned down.
        v.0.borrow_mut().mum = false;
        let _ = f.settle(|_| Some(80), |_| None);
        assert_eq!(v.levels(), [scale().raw(80), -60 * 256]);
        // One that doesn't tell even then: not at full level any more, nor above the cap.
        let mut f = fixed();
        let v = Fake::at(2, &[-30 * 256]);
        assert!(f.hold(&qx13(), &v, None));
        v.0.borrow_mut().mum = true;
        assert!(off(&mut f, Some(80), Some(25)).is_empty());
        let _ = f.settle(|_| Some(80), |_| None);
        assert_eq!(v.levels(), [scale().raw(25)]);
    }

    #[test]
    fn a_dac_that_refuses_is_not_held() {
        let mut f = fixed();
        let v = Fake::at(2, &[-30 * 256]);
        v.0.borrow_mut().refuses = true;
        assert!(!f.hold(&qx13(), &v, None));
        // Nor one whose levels can't be read: they couldn't be put back.
        v.0.borrow_mut().gone = true;
        let writes = v.writes();
        assert!(!f.hold(&qx13(), &v, None));
        assert_eq!(v.writes(), writes);
    }

    #[test]
    fn a_channel_left_at_full_level_goes_back_later() {
        let mut f = fixed();
        let v = Fake::at(2, &[-30 * 256, -30 * 256]);
        v.0.borrow_mut().half = true;
        assert!(!f.hold(&qx13(), &v, None));
        // (The way back sets the first channel again, and stops at the second, too.)
        v.0.borrow_mut().levels = vec![0, -30 * 256];
        v.0.borrow_mut().half = false;
        off(&mut f, None, None);
        assert_eq!(v.levels(), [-30 * 256, -30 * 256]);
    }

    #[test]
    fn one_that_refuses_to_go_back_is_asked_again() {
        let mut f = fixed();
        let v = Fake::at(2, &[-30 * 256]);
        assert!(f.hold(&qx13(), &v, None));
        v.0.borrow_mut().refuses = true;
        off(&mut f, None, None);
        assert_eq!(v.levels(), [0]);
        v.0.borrow_mut().refuses = false;
        let _ = f.settle(|_| None, |_| None);
        assert_eq!(v.levels(), [-30 * 256]);
        let writes = v.writes();
        let _ = f.settle(|_| None, |_| None);
        assert_eq!(v.writes(), writes);
    }

    #[test]
    fn a_dac_given_back_is_forgotten() {
        let mut f = fixed();
        let v = Fake::at(2, &[-30 * 256]);
        assert!(f.hold(&qx13(), &v, None));
        f.forget(7);
        // Android has it, at the level it had: nothing of ours is written to it any more.
        off(&mut f, Some(40), None);
        assert_eq!(v.writes(), 1);
        // Plugged in again (another id): where it stands then is what it goes back to.
        f.set(only(QX13), |_| None, |_| None);
        let v = Fake::at(2, &[-12 * 256]);
        assert!(f.hold(&Dac { usb_id: 8, ..qx13() }, &v, None));
        assert_eq!(f.back(8, v.control()), Some(&[-12 * 256][..]));
        // One gone without a word is no trouble.
        v.0.borrow_mut().gone = true;
        off(&mut f, None, None);
        assert_eq!(v.writes(), 1);
    }
}
