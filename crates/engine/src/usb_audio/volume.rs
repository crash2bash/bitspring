//! The DAC's own volume: the volume control of a feature unit on the playback path (UAC 1.0
//! §5.2.2.4.3.2, UAC 2.0 §5.2.5.7.2).
//!
//! While our driver holds a DAC, Android's volume keys no longer reach it, and the app has no
//! volume of its own for local outputs (it plays bit-perfect). A DAC with a knob doesn't mind;
//! a dongle without one plays at whatever level it was left at. Its feature unit, when it has
//! one, is the way: the DAC applies it itself, so the samples we send stay untouched.
//!
//! Hardware we can't try (most DACs we know of, the FiiO Q7 among them, have no feature unit)
//! is handled conservatively: only a control the host may set, never a read-only one; a range
//! that makes no sense means no control at all; mute is never touched; nothing is made louder
//! unless asked; and the level found is given back with the DAC once we changed it.
//!
//! The pure part (which control, the percent scale) builds everywhere; the part that talks to
//! the DAC builds where [`super::stream`] does.

use super::descriptors::{Access, FeatureUnit};
use super::requests::VOLUME_SILENCE;
use super::requests::VolumeRange;

/// The percent scale covers at most this much of the top of a DAC's range, in dB: a level
/// further down is inaudible in practice, and a scale over a −127 dB range would crowd
/// everything useful into its top quarter.
const SPAN_DB: i32 = 60;
/// Volume values count in 1/256 dB.
const PER_DB: i32 = 256;

// ---------------------------------------------------------------------------------------------
// Which control
// ---------------------------------------------------------------------------------------------

/// The feature unit channels that carry a stream's volume.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VolumeControl {
    pub unit: u8,
    /// `[0]`: the master channel. `[1, 2]`: no master, so left and right, always set together
    /// (and read from the first).
    pub channels: Vec<u8>,
}

/// The volume control of a stream whose path has these feature units (stream side first): the
/// first unit whose master channel has a volume the host can set, else the first whose logical
/// channels 1 and 2 both do. A read-only volume is never used; None when there is no settable
/// one.
pub fn find_control(units: &[FeatureUnit]) -> Option<VolumeControl> {
    let settable = |u: &FeatureUnit, channel: usize| u.channels.get(channel).is_some_and(|c| c.volume == Access::Programmable);
    units
        .iter()
        .find(|u| settable(u, 0))
        .map(|u| VolumeControl { unit: u.id, channels: vec![0] })
        .or_else(|| units.iter().find(|u| settable(u, 1) && settable(u, 2)).map(|u| VolumeControl { unit: u.id, channels: vec![1, 2] }))
}

// ---------------------------------------------------------------------------------------------
// The percent scale
// ---------------------------------------------------------------------------------------------

/// A volume control's range, sanitised, and the percent scale over it. Values are in 1/256 dB.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Scale {
    /// The lowest real level (silence, when the DAC offers it, is apart: [`Scale::silence`]).
    pub min: i16,
    pub max: i16,
    /// The step between levels, counted from `min`; always positive.
    pub res: i16,
    /// The range's minimum was [`VOLUME_SILENCE`]: −∞ dB can be set.
    pub silence: bool,
}

impl Scale {
    /// The scale for a range as the DAC states it. A minimum of [`VOLUME_SILENCE`] means
    /// silence can be set: remembered as [`Scale::silence`], and the lowest real level is one
    /// step above it. A step of zero or less is taken as 1 (1/256 dB). None when no range is
    /// left (min ≥ max).
    pub fn new(min: i16, max: i16, res: i16) -> Option<Self> {
        let res = if res <= 0 { 1 } else { res };
        let silence = min == VOLUME_SILENCE;
        // (−32768 + a positive i16 always fits.)
        let min = if silence { min + res } else { min };
        (min < max).then_some(Self { min, max, res, silence })
    }

    /// The scale for a UAC 2.0 RANGE answer: the lowest minimum, the highest maximum and the
    /// smallest positive step of all its subranges.
    pub fn from_ranges(ranges: &[VolumeRange]) -> Option<Self> {
        let min = ranges.iter().map(|r| r.min).min()?;
        let max = ranges.iter().map(|r| r.max).max()?;
        let res = ranges.iter().map(|r| r.res).filter(|&r| r > 0).min().unwrap_or(1);
        Self::new(min, max, res)
    }

    /// What every one of `scales` can do, for channels set together: the highest minimum, the
    /// lowest maximum, the coarsest step; silence only if all have it.
    pub fn common(scales: &[Self]) -> Option<Self> {
        let first = scales.first()?;
        let mut s = *first;
        for o in &scales[1..] {
            s.min = s.min.max(o.min);
            s.max = s.max.min(o.max);
            s.res = s.res.max(o.res);
            s.silence &= o.silence;
        }
        (s.min < s.max).then_some(s)
    }

    /// The part of the range the percent scale covers: its top 60 dB, or all of a smaller one.
    pub fn span(&self) -> i32 {
        (i32::from(self.max) - i32::from(self.min)).min(SPAN_DB * PER_DB)
    }

    /// The value to set for `percent` (0..=100; above counts as 100): linear in dB over
    /// [`Scale::span`] up to `max` at 100 %, rounded to the DAC's steps counted from `min` and
    /// kept within the range. 0 % is the lowest the DAC offers: silence if it can, else `min`.
    pub fn raw(&self, percent: u32) -> i16 {
        if percent == 0 {
            return if self.silence { VOLUME_SILENCE } else { self.min };
        }
        if percent >= 100 {
            return self.max;
        }
        let (min, max, res) = (f64::from(self.min), f64::from(self.max), f64::from(self.res));
        let target = max - f64::from(self.span()) * (1.0 - f64::from(percent) / 100.0);
        let stepped = min + ((target - min) / res).round() * res;
        stepped.clamp(min, max) as i16
    }

    /// The highest percent whose value ([`Scale::raw`]) is no louder than `raw`: a level to
    /// remember for it that never sets the DAC louder than it stood (where [`Scale::percent`]
    /// rounds to the nearest, and gives 1 % to a level far below the span).
    pub fn at_most(&self, raw: i16) -> u32 {
        (0..=100).rev().find(|&p| self.raw(p) <= raw).unwrap_or(0)
    }

    /// The percent a value read from the DAC stands for, to the nearest percent. Silence and
    /// the minimum are 0 %; anything else above them is at least 1 %, however far below the
    /// scale's span it is, so a level that still sounds never reads as off.
    pub fn percent(&self, raw: i16) -> u32 {
        if raw == VOLUME_SILENCE || raw <= self.min {
            return 0;
        }
        let below = f64::from(self.max) - f64::from(raw);
        (100.0 * (1.0 - below / f64::from(self.span()))).round().clamp(1.0, 100.0) as u32
    }
}

/// `level` is the full one, `full`, as a DAC with steps of `res` may tell it: one that rounds is
/// less than a step below.
#[cfg(any(target_os = "android", target_os = "linux", test))]
pub(super) fn at_full(level: i16, full: i16, res: i16) -> bool {
    i32::from(level) > i32::from(full) - i32::from(res.max(1))
}

/// Where a DAC's own volume goes, channel by channel, when a listening check's cap is lifted
/// while it still plays: `target` (the level the listener last set; None = none set, so the
/// channel's level before the check), but never louder than the channel stood before the check
/// (`before`, read when the cap first held it down), nor than it stands now where the listener
/// turned it below where the cap (`ceiling`) had put it. One value for each channel in `live`.
pub fn after_listening_check(target: Option<i16>, before: Option<&[i16]>, live: &[i16], ceiling: i16) -> Vec<i16> {
    live.iter()
        .enumerate()
        .map(|(i, &now)| {
            let was = before.and_then(|b| b.get(i)).copied();
            let mut level = target.or(was).unwrap_or(now);
            if let Some(w) = was {
                level = level.min(w);
            }
            // (Where the cap put it: the lower of its level before and the cap.)
            let held = was.map_or(ceiling, |w| w.min(ceiling));
            if now < held {
                level = level.min(now);
            }
            level
        })
        .collect()
}

// ---------------------------------------------------------------------------------------------
// Without a control: the same scale as a gain
// ---------------------------------------------------------------------------------------------

/// The gain `percent` stands for on a DAC with no volume of its own, where the player scales
/// the samples instead (see `output::Playback::volume`): the same scale as a control's, linear
/// in dB over [`SPAN_DB`] down from full level. 100 % (and above) is exactly 1.0, where nothing
/// is scaled; 0 % is silence.
pub fn software_gain(percent: u32) -> f32 {
    match percent {
        0 => 0.0,
        100.. => 1.0,
        p => 10f64.powf(-f64::from(SPAN_DB) * (1.0 - f64::from(p) / 100.0) / 20.0) as f32,
    }
}

// ---------------------------------------------------------------------------------------------
// On the device
// ---------------------------------------------------------------------------------------------

#[cfg(any(target_os = "android", target_os = "linux", test))]
pub use device::Volume;
#[cfg(any(target_os = "android", target_os = "linux", test))]
pub(super) use device::{Found, Spec, give_back_levels};

#[cfg(any(target_os = "android", target_os = "linux", test))]
mod device {
    use std::sync::{Arc, Mutex, MutexGuard, Weak};

    use super::super::requests::{ControlRequest, parse_i16, uac1, uac2, volume_to_db};
    use super::super::raised::{Keeper, Unit};
    use super::super::stream::{Shared, Transport, UsbDac, soft};
    use super::super::{StreamAlt, UacVersion, UsbAudioError};
    use super::super::descriptors::Access;
    use super::{Scale, VolumeControl, find_control};

    /// Subranges asked for in a volume RANGE request at most.
    const MAX_SUBRANGES: u16 = 16;

    fn lock<V>(m: &Mutex<V>) -> MutexGuard<'_, V> {
        m.lock().unwrap_or_else(|p| p.into_inner())
    }

    fn get_cur(uac: UacVersion, unit: u8, channel: u8, interface: u8) -> ControlRequest {
        match uac {
            UacVersion::Uac1 => uac1::get_volume(unit, channel, interface, uac1::VolumeAttr::Cur),
            UacVersion::Uac2 => uac2::get_volume(unit, channel, interface),
        }
    }

    fn set_cur(uac: UacVersion, unit: u8, channel: u8, interface: u8, raw: i16) -> ControlRequest {
        match uac {
            UacVersion::Uac1 => uac1::set_volume(unit, channel, interface, raw),
            UacVersion::Uac2 => uac2::set_volume(unit, channel, interface, raw),
        }
    }

    fn db(raw: i16) -> String {
        volume_to_db(raw).map_or("−∞ dB".to_string(), |d| format!("{d:.2} dB"))
    }

    /// A volume control's levels as our driver first found them on a DAC, to give back with it
    /// once we changed them (see [`give_back_levels`]).
    #[derive(Debug)]
    pub(in crate::usb_audio) struct Found {
        uac: UacVersion,
        interface: u8,
        unit: u8,
        /// (channel, raw CUR) as found.
        levels: Vec<(u8, i16)>,
        /// Set through us since.
        changed: bool,
        /// Left at full level by a run of ours that was killed, and still to go down to `levels`
        /// (see [`UsbDac::bring_down`]).
        left: bool,
    }

    /// The volume control of one input terminal's path and its scale, kept on the `UsbDac` so
    /// the next stream doesn't ask the DAC again.
    #[derive(Debug, Clone)]
    pub(in crate::usb_audio) struct Spec {
        control: VolumeControl,
        scale: Scale,
    }

    /// Write back the levels found (see [`Found`]) that were changed through us, so Android
    /// gets the DAC at the level it had. Called as the DAC is given back, before its interfaces
    /// are released (requests only go to interfaces we hold), and only while the device is
    /// there. Failures are only logged.
    pub(in crate::usb_audio) fn give_back_levels<T: Transport>(shared: &Shared<T>) {
        if shared.is_gone() {
            return;
        }
        let found = std::mem::take(&mut *lock(&shared.volume_found));
        for f in found.iter().filter(|f| f.changed) {
            let mut all = true;
            for &(channel, raw) in &f.levels {
                match shared.control_out(set_cur(f.uac, f.unit, channel, f.interface, raw)) {
                    Ok(()) => log::info!("USB audio: volume of unit {} channel {channel} given back at {} as found", f.unit, db(raw)),
                    Err(UsbAudioError::DeviceGone) => return,
                    Err(e) => {
                        log::warn!("USB audio: giving the volume of unit {} channel {channel} back: {e}", f.unit);
                        all = false;
                    }
                }
            }
            // (Where one refused, the next time the DAC is ours it is tried again.)
            if all && let Some(k) = shared.keeper.get() {
                k.remove(f.unit);
            }
        }
    }

    /// A DAC's own volume, in percent of its [`Scale`]. It doesn't keep the DAC: once the
    /// `UsbDac` and its streams are gone (the DAC given back to Android), every call is
    /// [`UsbAudioError::DeviceGone`]. Calls may come from any thread, also while a stream plays
    /// (usbfs puts control transfers in turn).
    pub struct Volume<T: Transport> {
        shared: Weak<Shared<T>>,
        uac: UacVersion,
        interface: u8,
        control: VolumeControl,
        scale: Scale,
    }

    // (By hand: a derive would ask for `T: Clone`.)
    impl<T: Transport> Clone for Volume<T> {
        fn clone(&self) -> Self {
            Self {
                shared: self.shared.clone(),
                uac: self.uac,
                interface: self.interface,
                control: self.control.clone(),
                scale: self.scale,
            }
        }
    }

    impl<T: Transport> std::fmt::Debug for Volume<T> {
        fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            f.debug_struct("Volume").field("control", &self.control).field("scale", &self.scale).finish()
        }
    }

    impl<T: Transport> Volume<T> {
        fn shared(&self) -> Result<Arc<Shared<T>>, UsbAudioError> {
            self.shared.upgrade().filter(|s| !s.is_gone()).ok_or(UsbAudioError::DeviceGone)
        }

        pub fn control(&self) -> &VolumeControl {
            &self.control
        }

        pub fn scale(&self) -> Scale {
            self.scale
        }

        /// The value set now (of the first channel, for a pair).
        pub fn raw(&self) -> Result<i16, UsbAudioError> {
            let s = self.shared()?;
            let answer = s.control_in(get_cur(self.uac, self.control.unit, self.control.channels[0], self.interface))?;
            parse_i16(&answer)
        }

        /// Every channel's value now, in the control's channel order.
        pub fn raws(&self) -> Result<Vec<i16>, UsbAudioError> {
            let s = self.shared()?;
            self.control
                .channels
                .iter()
                .map(|&channel| parse_i16(&s.control_in(get_cur(self.uac, self.control.unit, channel, self.interface))?))
                .collect()
        }

        /// Set every channel to its own value (as [`Self::raws`] gives them).
        pub fn set_raws(&self, raws: &[i16]) -> Result<(), UsbAudioError> {
            let s = self.shared()?;
            if let Some(f) = lock(&s.volume_found).iter_mut().find(|f| f.unit == self.control.unit) {
                f.changed = true;
            }
            for (&channel, &raw) in self.control.channels.iter().zip(raws) {
                s.control_out(set_cur(self.uac, self.control.unit, channel, self.interface, raw))?;
            }
            self.placed(&s);
            Ok(())
        }

        /// It stands where it is meant to: nothing a killed run left is to be put right any more.
        fn placed(&self, s: &Shared<T>) {
            if let Some(f) = lock(&s.volume_found).iter_mut().find(|f| f.unit == self.control.unit) {
                f.left = false;
            }
        }

        /// From here on the DAC is to be at full level, also where a killed run left it there. The
        /// levels it is to be given back at, channel by channel.
        pub fn held_at_full(&self) -> Option<Vec<i16>> {
            let s = self.shared().ok()?;
            self.placed(&s);
            lock(&s.volume_found).iter().find(|f| f.unit == self.control.unit).map(|f| f.levels.iter().map(|l| l.1).collect())
        }

        /// The DAC is about to go to full level: note on disk the levels it is to be given back
        /// at, so that they outlive a kill (see [`super::super::raised`]). False if they can't be.
        pub fn note_found(&self) -> bool {
            let Ok(s) = self.shared() else { return false };
            let Some(k) = s.keeper.get() else { return true };
            let levels = lock(&s.volume_found).iter().find(|f| f.unit == self.control.unit).map(|f| f.levels.clone());
            levels.is_none_or(|levels| k.put(Unit { unit: self.control.unit, full: self.scale.raw(100), levels }))
        }

        /// The level now, in percent.
        pub fn get(&self) -> Result<u32, UsbAudioError> {
            Ok(self.scale.percent(self.raw()?))
        }

        /// Set the level, in percent (see [`Scale::raw`]); both channels of a pair.
        pub fn set(&self, percent: u32) -> Result<(), UsbAudioError> {
            let s = self.shared()?;
            let raw = self.scale.raw(percent);
            // Marked before sending: a failure halfway may still have changed something.
            if let Some(f) = lock(&s.volume_found).iter_mut().find(|f| f.unit == self.control.unit) {
                f.changed = true;
            }
            for &channel in &self.control.channels {
                s.control_out(set_cur(self.uac, self.control.unit, channel, self.interface, raw))?;
            }
            self.placed(&s);
            Ok(())
        }
    }

    impl<T: Transport> UsbDac<T> {
        /// The DAC's own volume on the path of the stream on alt `alt_setting` of `interface`
        /// (see [`find_control`]), with its range asked of the DAC once per `UsbDac`. Ok(None):
        /// no usable control (none, read-only only, a range that makes no sense, or requests
        /// it refuses). Err only when the device is gone. The first time a control is found its
        /// levels are noted, to be given back with the DAC if we change them.
        /// Whether the descriptors give the stream on alt `alt_setting` of `interface` any
        /// volume the host may set, on any channel, whether or not it answers and whether or
        /// not [`find_control`] can use it (one on a single channel of two isn't a control we
        /// move, but that channel may stand at any level).
        pub fn advertises_volume(&self, interface: u8, alt_setting: u8) -> bool {
            self.function
                .streams
                .iter()
                .find(|a| a.interface == interface && a.alt_setting == alt_setting)
                .is_some_and(|a| a.feature_units.iter().any(|u| u.channels.iter().any(|c| c.volume == Access::Programmable)))
        }

        pub fn volume(&self, interface: u8, alt_setting: u8) -> Result<Option<Volume<T>>, UsbAudioError> {
            let Some(alt) = self.function.streams.iter().find(|a| a.interface == interface && a.alt_setting == alt_setting) else {
                return Ok(None);
            };
            let link = alt.terminal_link;
            // (None to be found once is none, unless we know of one left at full level: a DAC may
            // not have answered for a moment.)
            let left = || self.shared.keeper.get().is_some_and(Keeper::any);
            let cached = lock(&self.volumes).iter().find(|v| v.0 == link).map(|v| v.1.clone()).filter(|v| v.is_some() || !left());
            let spec = match cached {
                Some(spec) => spec,
                None => {
                    let spec = self.find_volume(alt)?;
                    let mut volumes = lock(&self.volumes);
                    volumes.retain(|v| v.0 != link);
                    volumes.push((link, spec.clone()));
                    spec
                }
            };
            if let Some(s) = &spec {
                self.bring_down(s.control.unit)?;
            }
            Ok(spec.map(|Spec { control, scale }| Volume {
                shared: Arc::downgrade(&self.shared),
                uac: self.function.uac,
                interface: self.function.control_interface,
                control,
                scale,
            }))
        }

        /// Note in `keeper` the levels the DAC goes back to Android at while it is held at full
        /// level. One an app killed meanwhile left there goes back to them now, before anything
        /// else is done with it (or once its volume is found, if it only tells it later).
        pub fn keep_levels(&self, keeper: Keeper) {
            let left_at_full = keeper.any();
            let _ = self.shared.keeper.set(keeper);
            if !left_at_full {
                return;
            }
            for alt in &self.function.streams {
                if let Err(e) = self.volume_beforehand(alt.interface, alt.alt_setting) {
                    log::warn!("USB audio: looking for a volume left at full level: {e}");
                    return;
                }
            }
        }

        /// [`UsbDac::volume`] before a stream runs on that alt: a DAC that has none to give yet is
        /// asked again once one does.
        pub fn volume_beforehand(&self, interface: u8, alt_setting: u8) -> Result<Option<Volume<T>>, UsbAudioError> {
            let link = self.function.streams.iter().find(|a| a.interface == interface && a.alt_setting == alt_setting).map(|a| a.terminal_link);
            let known = lock(&self.volumes).iter().any(|v| Some(v.0) == link);
            let found = self.volume(interface, alt_setting)?;
            // (An answer had while a stream ran stands.)
            if found.is_none() && !known {
                lock(&self.volumes).retain(|v| Some(v.0) != link);
            }
            Ok(found)
        }

        /// A unit a killed run of ours left at full level goes down to where it stood before. One
        /// that refuses is asked again each time its volume is looked up (as a stream starts, too)
        /// until it takes it, or another level.
        fn bring_down(&self, unit: u8) -> Result<(), UsbAudioError> {
            let left = lock(&self.shared.volume_found).iter().find(|f| f.unit == unit && f.left).map(|f| (f.uac, f.interface, f.levels.clone()));
            let Some((uac, interface, levels)) = left else { return Ok(()) };
            let mut down = true;
            for (channel, raw) in levels {
                if soft(self.shared.control_out(set_cur(uac, unit, channel, interface, raw)))?.is_none() {
                    log::warn!("USB audio: the volume of unit {unit} channel {channel}, left at full level, doesn't go down to {} yet", db(raw));
                    down = false;
                }
            }
            if down && let Some(f) = lock(&self.shared.volume_found).iter_mut().find(|f| f.unit == unit) {
                f.left = false;
            }
            Ok(())
        }

        fn find_volume(&self, alt: &StreamAlt) -> Result<Option<Spec>, UsbAudioError> {
            let Some(control) = find_control(&alt.feature_units) else { return Ok(None) };
            let unit = control.unit;
            let mut scales = Vec::new();
            for &channel in &control.channels {
                match self.volume_range(unit, channel)? {
                    Some(s) => scales.push(s),
                    None => return Ok(None),
                }
            }
            let Some(scale) = Scale::common(&scales) else {
                log::info!("USB audio: the volumes of unit {unit} channels {:?} have no range in common ({scales:?}): not used", control.channels);
                return Ok(None);
            };
            // The levels as found, for giving them back (only the first time this unit is found).
            let uac = self.function.uac;
            let interface = self.function.control_interface;
            let mut levels = Vec::new();
            for &channel in &control.channels {
                match soft(self.shared.control_in(get_cur(uac, unit, channel, interface)).and_then(|a| parse_i16(&a)))? {
                    Some(raw) => levels.push((channel, raw)),
                    None => {
                        log::info!("USB audio: the volume of unit {unit} channel {channel} can't be read: not used");
                        return Ok(None);
                    }
                }
            }
            log::info!(
                "USB audio: volume on unit {unit} channels {:?}: {} to {} in steps of {}{}, now {}",
                control.channels,
                db(scale.min),
                db(scale.max),
                db(scale.res),
                if scale.silence { ", and silence" } else { "" },
                db(levels[0].1),
            );
            if lock(&self.shared.volume_found).iter().any(|f| f.unit == unit) {
                return Ok(Some(Spec { control, scale }));
            }
            // Left at full level by a run of ours that was killed: what it stood at before is
            // what was found, and where it goes now (see `bring_down`).
            let left = self.shared.keeper.get().and_then(|k| Some((k, k.get(unit)?)));
            let before = left.as_ref().and_then(|(_, u)| u.before(&levels, scale.res));
            let was_left = before.is_some();
            if let Some(before) = before {
                log::info!("USB audio: unit {unit} was left at full level by a run that was killed: back to {} as first found", db(before[0].1));
                if let Some((k, u)) = &left {
                    k.claim(Unit { levels: before.clone(), ..u.clone() });
                }
                levels = before;
            } else if let Some((k, _)) = left {
                log::info!("USB audio: unit {unit} no longer stands at the full level it was left at: taken as it is");
                k.remove(unit);
            }
            lock(&self.shared.volume_found).push(Found { uac, interface, unit, levels, changed: was_left, left: was_left });
            Ok(Some(Spec { control, scale }))
        }

        /// A channel's volume range (UAC 1.0: GET_MIN, GET_MAX, GET_RES; UAC 2.0: GET RANGE,
        /// asking the subrange count first), as a [`Scale`]. None, logged with
        /// the numbers, when the DAC refuses a request or the range makes no sense.
        fn volume_range(&self, unit: u8, channel: u8) -> Result<Option<Scale>, UsbAudioError> {
            let iface = self.function.control_interface;
            let get_i16 = |req| soft(self.shared.control_in(req).and_then(|a| parse_i16(&a)));
            match self.function.uac {
                UacVersion::Uac1 => {
                    let attr = |a| uac1::get_volume(unit, channel, iface, a);
                    let min = get_i16(attr(uac1::VolumeAttr::Min))?;
                    let max = get_i16(attr(uac1::VolumeAttr::Max))?;
                    // (A RES the DAC doesn't answer, or answers 0: 1/256 dB.)
                    let res = get_i16(attr(uac1::VolumeAttr::Res))?;
                    let scale = min.zip(max).and_then(|(min, max)| Scale::new(min, max, res.unwrap_or(1)));
                    if scale.is_none() {
                        log::info!(
                            "USB audio: no usable volume on unit {unit} channel {channel}: min {min:?}, max {max:?}, res {res:?} (1/256 dB)"
                        );
                    }
                    Ok(scale)
                }
                UacVersion::Uac2 => {
                    let head = soft(self.shared.control_in(uac2::get_volume_range(unit, channel, iface, uac2::range_len(0, 2))))?;
                    let n = match head.as_deref().map(uac2::parse_range_count) {
                        Some(Ok(n)) if n > 0 => n.min(MAX_SUBRANGES),
                        other => {
                            log::info!("USB audio: no usable volume on unit {unit} channel {channel}: RANGE count {other:?}");
                            return Ok(None);
                        }
                    };
                    let full = soft(self.shared.control_in(uac2::get_volume_range(unit, channel, iface, uac2::range_len(n, 2))))?;
                    let ranges = full.as_deref().map(uac2::parse_volume_ranges);
                    let scale = match &ranges {
                        Some(Ok(r)) => Scale::from_ranges(r),
                        _ => None,
                    };
                    if scale.is_none() {
                        log::info!("USB audio: no usable volume on unit {unit} channel {channel}: RANGE {ranges:?}");
                    }
                    Ok(scale)
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::super::descriptors::FeatureControls;
    use super::super::fixtures;
    use super::super::parse;
    use super::*;

    #[test]
    fn at_most_never_sets_louder_than_the_level() {
        // −100 dB .. 0 dB in 1/256 dB steps: the percent scale covers the top 60 dB.
        let s = Scale { min: -100 * 256, max: 0, res: 1, silence: false };
        assert_eq!(s.at_most(0), 100);
        assert_eq!(s.at_most(-90 * 256), 0, "below the span: 0 %, not the 1 % shown");
        assert_eq!(s.percent(-90 * 256), 1);
        for raw in [-30 * 256 - 77, -12 * 256 - 5, -59 * 256] {
            let p = s.at_most(raw);
            assert!(s.raw(p) <= raw && s.raw(p + 1) > raw, "{raw}: {p}");
        }
    }

    #[test]
    fn after_listening_check_is_never_louder_than_before_or_than_turned_down() {
        // Remembered level above where the DAC stood before the check: the level before.
        assert_eq!(after_listening_check(Some(-1000), Some(&[-3000, -3000]), &[-4000, -4000], -4000), vec![-3000, -3000]);
        // Remembered level below it: the remembered one.
        assert_eq!(after_listening_check(Some(-5000), Some(&[-3000, -3000]), &[-4000, -4000], -4000), vec![-5000, -5000]);
        // Turned below the cap during the check (one channel): that channel stays there.
        assert_eq!(after_listening_check(Some(-1000), Some(&[-1000, -1000]), &[-6000, -4000], -4000), vec![-6000, -1000]);
        // Below the cap from the start (the DAC stood there before): not a turn-down, back to before.
        assert_eq!(after_listening_check(Some(-1000), Some(&[-5000, -5000]), &[-5000, -5000], -4000), vec![-5000, -5000]);
        // Nothing remembered: the level before the check.
        assert_eq!(after_listening_check(None, Some(&[-2000, -2500]), &[-4000, -4000], -4000), vec![-2000, -2500]);
        // Nothing known before the check: the remembered level, or the cap's where it was turned lower.
        assert_eq!(after_listening_check(Some(-1000), None, &[-4000, -4500], -4000), vec![-1000, -4500]);
        assert_eq!(after_listening_check(None, None, &[-4000], -4000), vec![-4000]);
        // Silence is the lowest of all.
        assert_eq!(after_listening_check(Some(-1000), Some(&[VOLUME_SILENCE]), &[VOLUME_SILENCE], -4000), vec![VOLUME_SILENCE]);
    }

    fn unit(id: u8, volumes: &[Access]) -> FeatureUnit {
        FeatureUnit { id, channels: volumes.iter().map(|&volume| FeatureControls { mute: Access::Programmable, volume, raw: 0 }).collect() }
    }

    /// The control on each fixture's playback path.
    fn control_of(raw: Vec<u8>) -> Option<VolumeControl> {
        let dev = parse(&raw).unwrap();
        find_control(&dev.playback().unwrap().streams[0].feature_units)
    }

    #[test]
    fn which_control() {
        assert_eq!(control_of(fixtures::q7_like()), Some(VolumeControl { unit: 0x0A, channels: vec![0] }));
        assert_eq!(control_of(fixtures::uac1_adaptive_dongle()), Some(VolumeControl { unit: 2, channels: vec![0] }));
        // No master volume: left and right.
        assert_eq!(control_of(fixtures::uac1_async_24bit()), Some(VolumeControl { unit: 5, channels: vec![1, 2] }));
        assert_eq!(control_of(fixtures::uac2_clock_selector()), Some(VolumeControl { unit: 0x05, channels: vec![1, 2] }));
        // Read-only volume only, and no feature unit at all (the Q7): nothing.
        assert_eq!(control_of(fixtures::uac2_read_only_volume()), None);
        assert_eq!(control_of(fixtures::q7_real()), None);
        assert_eq!(control_of(fixtures::uac2_clock_loop()), None);
        let dev = parse(&fixtures::uac2_read_only_volume()).unwrap();
        let ro = &dev.playback().unwrap().streams[0].feature_units[0];
        assert_eq!((ro.id, ro.channels.len()), (0x0B, 3));
        assert!(ro.channels.iter().all(|c| c.volume == Access::ReadOnly), "found, but read-only");
        assert_eq!(ro.channels[0].mute, Access::Programmable);

        use Access::{Programmable, ReadOnly};
        // A read-only unit first, a settable one behind it: the settable one.
        let units = [unit(3, &[ReadOnly, ReadOnly, ReadOnly]), unit(4, &[Access::None, Programmable, Programmable])];
        assert_eq!(find_control(&units), Some(VolumeControl { unit: 4, channels: vec![1, 2] }));
        // A master anywhere wins over a pair earlier on the path.
        let units = [unit(3, &[Access::None, Programmable, Programmable]), unit(4, &[Programmable])];
        assert_eq!(find_control(&units), Some(VolumeControl { unit: 4, channels: vec![0] }));
        // Only one channel settable: no pair.
        assert_eq!(find_control(&[unit(3, &[Access::None, Programmable, ReadOnly])]), None);
        assert_eq!(find_control(&[unit(3, &[Access::None, Programmable])]), None);
        assert_eq!(find_control(&[]), None);
    }

    const DB: i16 = 256;

    #[test]
    fn odd_ranges() {
        // min ≥ max: none.
        assert_eq!(Scale::new(0, 0, 1), None);
        assert_eq!(Scale::new(10, -10, 1), None);
        // A step of 0 or less: 1/256 dB.
        assert_eq!(Scale::new(-60 * DB, 0, 0).unwrap().res, 1);
        assert_eq!(Scale::new(-60 * DB, 0, -5).unwrap().res, 1);
        // Silence as the minimum: settable, the lowest real level one step above it.
        let s = Scale::new(VOLUME_SILENCE, 0, DB).unwrap();
        assert_eq!((s.min, s.silence), (-127 * DB, true));
        // Silence and nothing else up to the max: none.
        assert_eq!(Scale::new(VOLUME_SILENCE, VOLUME_SILENCE + DB, DB), None);
        // RANGE: lowest min, highest max, smallest positive step.
        let r = |min, max, res| VolumeRange { min, max, res };
        let s = Scale::from_ranges(&[r(-40 * DB, -20 * DB, DB), r(-20 * DB, 0, 128), r(-80 * DB, -60 * DB, 0)]).unwrap();
        assert_eq!((s.min, s.max, s.res, s.silence), (-80 * DB, 0, 128, false));
        assert_eq!(Scale::from_ranges(&[]), None);
        assert_eq!(Scale::from_ranges(&[r(0, 0, 0)]), None);
        // Two channels set together: what both can.
        let a = Scale::new(-60 * DB, 6 * DB, 128).unwrap();
        let b = Scale::new(VOLUME_SILENCE, 0, DB).unwrap();
        let c = Scale::common(&[a, b]).unwrap();
        assert_eq!((c.min, c.max, c.res, c.silence), (-60 * DB, 0, DB, false));
        assert_eq!(Scale::common(&[Scale::new(0, DB, 1).unwrap(), Scale::new(-DB, 0, 1).unwrap()]), None);
    }

    /// A fine step: every percent comes back as itself, and the ends are exact.
    #[test]
    fn round_trip_every_percent() {
        for (min, max) in [(-127 * DB, 0), (-60 * DB, 0), (-100 * DB, 12 * DB), (-30 * DB, 0), (-60 * DB + 1, 1)] {
            let s = Scale::new(min, max, 1).unwrap();
            for p in 0..=100 {
                assert_eq!(s.percent(s.raw(p)), p, "{p} % on {min}..{max}");
            }
            assert_eq!(s.raw(100), max);
            assert_eq!(s.raw(0), min);
            assert_eq!(s.raw(250), max, "above 100 % is 100 %");
        }
    }

    #[test]
    fn the_scale_in_db() {
        // −127..0 dB: the top 60 dB, 0.6 dB a percent.
        let s = Scale::new(-127 * DB, 0, 1).unwrap();
        assert_eq!(s.span(), 60 * 256);
        assert_eq!(s.raw(50), -30 * DB);
        assert_eq!(s.raw(1), (-59.4f64 * 256.0).round() as i16);
        assert_eq!(s.raw(0), -127 * DB, "the lowest it offers");
        // Below the span: 1 %, never 0, but the minimum itself is 0.
        assert_eq!(s.percent(-100 * DB), 1);
        assert_eq!(s.percent(-127 * DB + 1), 1);
        assert_eq!(s.percent(-127 * DB), 0);
        assert_eq!(s.percent(VOLUME_SILENCE), 0);
        assert_eq!(s.percent(5 * DB), 100, "above the max reads as 100 %");

        // A range smaller than 60 dB: all of it.
        let s = Scale::new(-24 * DB, 0, 1).unwrap();
        assert_eq!(s.span(), 24 * 256);
        assert_eq!(s.raw(50), -12 * DB);
        assert_eq!(s.raw(0), -24 * DB);

        // Above 0 dB: 100 % is the max, 50 % 30 dB under it.
        let s = Scale::new(-100 * DB, 12 * DB, 1).unwrap();
        assert_eq!((s.raw(100), s.raw(50)), (12 * DB, -18 * DB));

        // Silence settable: 0 % is silence, 1 % the bottom of the span.
        let s = Scale::new(VOLUME_SILENCE, 0, DB).unwrap();
        assert_eq!(s.raw(0), VOLUME_SILENCE);
        assert_eq!(s.raw(1), -59 * DB);
        assert_eq!(s.percent(-127 * DB), 0, "the lowest real level reads 0 %");
    }

    /// Coarse steps (1 dB, 2 dB): every value set is on the DAC's grid counted from min, never
    /// out of range, never lower for a higher percent, within half a step of the exact level,
    /// and reading it back and setting that again lands on the same value.
    /// The software scale: nothing at 100 %, silence at 0 %, and 0.6 dB a percent between.
    #[test]
    fn the_software_scale() {
        assert_eq!(software_gain(100), 1.0);
        assert_eq!(software_gain(250), 1.0);
        assert_eq!(software_gain(0), 0.0);
        let db = |p: u32| 20.0 * f64::from(software_gain(p)).log10();
        for p in 1..100 {
            assert!((db(p) + 0.6 * f64::from(100 - p)).abs() < 1e-5, "{p} %: {} dB", db(p));
            assert!(software_gain(p) < software_gain(p + 1));
        }
        assert!((db(50) + 30.0).abs() < 1e-5);
    }

    #[test]
    fn coarse_steps() {
        for (min, max, res) in [(-127 * DB, 0, DB), (-60 * DB, 0, 2 * DB), (-127 * DB + 64, 0, DB), (-30 * DB, 6 * DB, 2 * DB)] {
            let s = Scale::new(min, max, res).unwrap();
            let mut last = i16::MIN;
            for p in 1..100 {
                let raw = s.raw(p);
                assert_eq!((i32::from(raw) - i32::from(min)) % i32::from(res), 0, "{p} % on the grid");
                assert!((min..=max).contains(&raw));
                assert!(raw >= last, "monotonic at {p} %");
                last = raw;
                let exact = f64::from(max) - f64::from(s.span()) * (1.0 - f64::from(p) / 100.0);
                assert!((f64::from(raw) - exact).abs() <= f64::from(res) / 2.0 + 1e-9, "{p} %: {raw} vs {exact}");
                assert_eq!(s.raw(s.percent(raw)), raw, "{p} % read back and set again");
            }
            assert_eq!(s.raw(100), max);
        }
        // With 1 dB steps over 60 dB a key press of 2 % (1.2 dB) always moves the level.
        let s = Scale::new(-60 * DB, 0, DB).unwrap();
        for p in (2..=100).step_by(2) {
            assert!(s.raw(p) > s.raw(p - 2), "{p} %");
        }
    }

    // -----------------------------------------------------------------------------------------
    // On the fake device
    // -----------------------------------------------------------------------------------------

    use super::super::stream::tests::{Ev, Fake, Unit, errors, open, q7_fake, requests, silence, want};
    use super::super::fixed::{Dac, Fixed};
    use super::super::raised::{Keeper, Raised};
    use super::super::stream::give_back_orphan;
    use super::super::{UsbAudioError, UsbDac, UsbSpeed};

    fn uac2_unit(id: u8, cur: &[(u8, i16)], ranges: &[(i16, i16, i16)]) -> Unit {
        Unit {
            id,
            cur: cur.to_vec(),
            ranges: ranges.iter().map(|&(min, max, res)| VolumeRange { min, max, res }).collect(),
            ..Default::default()
        }
    }

    fn uac1_unit(id: u8, cur: &[(u8, i16)], min: Option<i16>, max: Option<i16>, res: Option<i16>) -> Unit {
        Unit { id, cur: cur.to_vec(), min, max, res, ..Default::default() }
    }

    /// SET CUR of the volume (wValue 0x02 << 8 | channel) on `unit`, AC interface 0: the bytes
    /// of each, in order.
    fn sets(fake: &Fake, unit: u8, channel: u8) -> Vec<i16> {
        requests(&fake.events(), 0x21, 0x01, 0x0200 | u16::from(channel), u16::from(unit) << 8)
            .iter()
            .map(|b| i16::from_le_bytes([b[0], b[1]]))
            .collect()
    }

    /// Requests that reached `unit` at all, and those to its mute control (selector 1).
    fn to_unit(fake: &Fake, unit: u8) -> (usize, usize) {
        let ev = fake.events();
        let reqs: Vec<u16> = ev
            .iter()
            .filter_map(|e| match e {
                Ev::Control(_, _, value, index, _) if (*index >> 8) as u8 == unit => Some(*value),
                _ => None,
            })
            .collect();
        (reqs.len(), reqs.iter().filter(|v| *v >> 8 == 0x01).count())
    }

    fn cur(fake: &Fake, unit: u8, channel: u8) -> i16 {
        fake.st().units.iter().find(|u| u.id == unit).unwrap().cur.iter().find(|c| c.0 == channel).unwrap().1
    }

    /// UAC 2.0, master channel (the Q7-like layout): RANGE asked count first, CUR read, the
    /// level set and read back, and the level found given back as the DAC is.
    #[test]
    fn uac2_master_volume() {
        let fake = Fake::with(|s| s.units = vec![uac2_unit(0x0A, &[(0, -20 * DB), (1, 0), (2, 0)], &[(-127 * DB, 0, DB)])]);
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        fake.clear();
        let v = dac.volume(1, 1).unwrap().unwrap();
        assert_eq!(v.control(), &VolumeControl { unit: 0x0A, channels: vec![0] });
        // RANGE with wLength 2 (the count), then 8 (one subrange), then CUR.
        let ranges = requests(&fake.events(), 0xA1, 0x02, 0x0200, 0x0A00);
        assert_eq!(ranges.len(), 2);
        assert_eq!(v.scale(), Scale { min: -127 * DB, max: 0, res: DB, silence: false });
        assert_eq!(v.get(), Ok(67), "−20 dB of the top 60");
        v.set(50).unwrap();
        assert_eq!(sets(&fake, 0x0A, 0), [-30 * DB]);
        assert_eq!((cur(&fake, 0x0A, 1), cur(&fake, 0x0A, 2)), (0, 0), "the channels are left alone");
        assert_eq!(v.get(), Ok(50));
        v.set(0).unwrap();
        assert_eq!(cur(&fake, 0x0A, 0), -127 * DB, "0 %: the lowest it offers (no silence here)");

        // Another stream (another alt on the same terminal): asked no more.
        fake.clear();
        assert!(dac.volume(1, 2).unwrap().is_some());
        assert!(fake.events().is_empty());

        // Given back: the level found first goes back before the interfaces are released.
        fake.clear();
        drop(dac);
        let ev = fake.events();
        assert_eq!(ev[0], Ev::Control(0x21, 0x01, 0x0200, 0x0A00, (-20 * DB).to_le_bytes().to_vec()));
        assert_eq!(ev[1..], [Ev::Release(1), Ev::Release(0), Ev::Attach(0), Ev::Attach(1)]);
        assert_eq!(cur(&fake, 0x0A, 0), -20 * DB);
        assert_eq!(to_unit(&fake, 0x0A).1, 0, "mute never touched");
        // An unknown alt: nothing.
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        assert!(dac.volume(1, 9).unwrap().is_none());
    }

    /// A DAC the listener wants at full volume, on the DAC itself (see [`super::super::fixed`]):
    /// full before the first stream, back at the level last set once let go, with nothing playing;
    /// and given back to Android at the level it was found at all the same.
    #[test]
    fn full_volume_on_the_dac() {
        use super::super::fixed::{Dac, Fixed};
        let fake = Fake::with(|s| s.units = vec![uac2_unit(0x0A, &[(0, -20 * DB), (1, 0), (2, 0)], &[(-127 * DB, 0, DB)])]);
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        let at = Dac { usb_id: 7, name: "Q7".into(), model: "2972:0047".into() };
        let yes = || std::collections::HashSet::from([at.id()]);
        let mut fixed = Fixed::default();
        fixed.set(yes(), |_| None, |_| None);
        let v = dac.volume(1, 1).unwrap().unwrap();
        assert!(fixed.hold(&at, &v, None));
        // Another alt on the same path is there already.
        assert!(fixed.hold(&at, &dac.volume(1, 2).unwrap().unwrap(), None));
        assert_eq!(sets(&fake, 0x0A, 0), [0]);
        fixed.set(Default::default(), |_| Some(50), |_| None);
        assert_eq!(sets(&fake, 0x0A, 0), [0, -30 * DB]);

        fixed.set(yes(), |_| None, |_| None);
        assert!(fixed.hold(&at, &v, None));
        drop(dac);
        assert_eq!(cur(&fake, 0x0A, 0), -20 * DB);
        // Let go only now: Android's, and left alone.
        fixed.set(Default::default(), |_| Some(50), |_| None);
        assert_eq!(cur(&fake, 0x0A, 0), -20 * DB);
    }

    /// UAC 1.0, master channel, silence settable (MIN = 0x8000) and no RES answer (1/256 dB).
    #[test]
    fn uac1_master_volume() {
        let unit = uac1_unit(2, &[(0, -10 * DB)], Some(VOLUME_SILENCE), Some(0), None);
        let fake = Fake::with(|s| s.units = vec![unit]);
        let dac = UsbDac::with_transport(fake.clone(), &fixtures::uac1_adaptive_dongle(), Some(UsbSpeed::Full)).unwrap();
        fake.clear();
        let v = dac.volume(1, 1).unwrap().unwrap();
        // GET_MIN, GET_MAX, GET_RES then GET_CUR, on the master channel of unit 2.
        let asked: Vec<u8> = fake.events().iter().filter_map(|e| if let Ev::Control(0xA1, r, 0x0200, 0x0200, _) = e { Some(*r) } else { None }).collect();
        assert_eq!(asked, [0x82, 0x83, 0x84, 0x81]);
        assert_eq!(v.scale(), Scale { min: VOLUME_SILENCE + 1, max: 0, res: 1, silence: true });
        assert_eq!(v.get(), Ok(83));
        v.set(0).unwrap();
        assert_eq!(cur(&fake, 2, 0), VOLUME_SILENCE, "0 %: silence");
        assert_eq!(v.get(), Ok(0));
        v.set(100).unwrap();
        assert_eq!(v.get(), Ok(100));
        assert_eq!(sets(&fake, 2, 0), [VOLUME_SILENCE, 0]);
        drop(dac);
        assert_eq!(sets(&fake, 2, 0), [VOLUME_SILENCE, 0, -10 * DB], "given back as found");
        assert_eq!(to_unit(&fake, 2).1, 0);
    }

    /// No master volume: left and right are set together and read from the left; both given
    /// back as each was found. UAC 2.0 and 1.0.
    #[test]
    fn both_channels_without_a_master() {
        let fake = Fake::with(|s| s.units = vec![uac2_unit(0x05, &[(0, 0), (1, -6 * DB), (2, -8 * DB)], &[(-100 * DB, 0, 128)])]);
        let dac = open(&fake, &fixtures::uac2_clock_selector(), UsbSpeed::High);
        let v = dac.volume(1, 1).unwrap().unwrap();
        assert_eq!(v.control().channels, [1, 2]);
        assert_eq!(v.get(), Ok(90), "read from the left");
        v.set(100).unwrap();
        assert_eq!((sets(&fake, 0x05, 1), sets(&fake, 0x05, 2), sets(&fake, 0x05, 0)), (vec![0], vec![0], vec![]));
        drop(dac);
        assert_eq!((sets(&fake, 0x05, 1), sets(&fake, 0x05, 2)), (vec![0, -6 * DB], vec![0, -8 * DB]));
        assert_eq!(to_unit(&fake, 0x05).1, 0, "the read-only master mute isn't touched either");

        let fake = Fake::with(|s| s.units = vec![uac1_unit(5, &[(1, -3 * DB), (2, -3 * DB)], Some(-64 * DB), Some(0), Some(DB))]);
        let dac = UsbDac::with_transport(fake.clone(), &fixtures::uac1_async_24bit(), Some(UsbSpeed::Full)).unwrap();
        let v = dac.volume(1, 2).unwrap().unwrap();
        assert_eq!((v.control().unit, v.control().channels.clone()), (5, vec![1, 2]));
        assert_eq!(v.get(), Ok(95));
        v.set(50).unwrap();
        assert_eq!((cur(&fake, 5, 1), cur(&fake, 5, 2)), (-30 * DB, -30 * DB));
        assert_eq!(to_unit(&fake, 5).1, 0);
    }

    /// A DAC with only a read-only volume, or none (the Q7): no control, and not one request
    /// to the unit.
    #[test]
    fn no_control_no_requests() {
        let fake = Fake::with(|s| s.units = vec![uac2_unit(0x0B, &[(0, 0), (1, 0), (2, 0)], &[(-60 * DB, 0, DB)])]);
        let dac = open(&fake, &fixtures::uac2_read_only_volume(), UsbSpeed::High);
        assert!(dac.volume(1, 1).unwrap().is_none());
        assert_eq!(to_unit(&fake, 0x0B), (0, 0));
        drop(dac);
        assert_eq!(to_unit(&fake, 0x0B), (0, 0));

        let fake = q7_fake(0);
        let dac = open(&fake, &fixtures::q7_real(), UsbSpeed::High);
        fake.clear();
        assert!(dac.volume(1, 1).unwrap().is_none());
        assert!(fake.events().is_empty());
    }

    /// A DAC that answers about its volume only once a stream runs: asked before one, it is
    /// asked again after; one asked once a stream runs isn't.
    #[test]
    fn a_dac_silent_beforehand_is_asked_again() {
        let mut unit = uac2_unit(0x0A, &[(0, -20 * DB)], &[(-127 * DB, 0, DB)]);
        unit.stall = true;
        let fake = Fake::with(|s| s.units = vec![unit]);
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        assert!(dac.volume_beforehand(1, 1).unwrap().is_none());
        fake.st().units[0].stall = false;
        assert_eq!(dac.volume(1, 1).unwrap().unwrap().get(), Ok(67));
        fake.clear();
        assert!(dac.volume_beforehand(1, 1).unwrap().is_some());
        assert!(fake.events().is_empty(), "what it answered is kept");

        // Silent with a stream running, too: that answer stands, and it isn't asked at every start.
        let mut unit = uac2_unit(0x0A, &[(0, -20 * DB)], &[(-127 * DB, 0, DB)]);
        unit.stall = true;
        let fake = Fake::with(|s| s.units = vec![unit]);
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        assert!(dac.volume(1, 1).unwrap().is_none());
        fake.clear();
        assert!(dac.volume_beforehand(1, 1).unwrap().is_none());
        assert!(dac.volume(1, 1).unwrap().is_none());
        assert!(fake.events().is_empty());
    }

    /// Ranges that make no sense, and requests the DAC refuses: no control, asked once.
    #[test]
    fn odd_ranges_are_refused() {
        let no_control = |unit: Unit, raw: Vec<u8>| {
            let id = unit.id;
            let fake = Fake::with(|s| s.units = vec![unit]);
            let dac = UsbDac::with_transport(fake.clone(), &raw, Some(UsbSpeed::High)).unwrap();
            let alt = dac.function().streams[0].alt_setting;
            assert!(dac.volume(1, alt).unwrap().is_none());
            let asked = to_unit(&fake, id).0;
            assert!(dac.volume(1, alt).unwrap().is_none());
            assert_eq!(to_unit(&fake, id).0, asked, "asked once");
            drop(dac);
            assert!(sets(&fake, id, 0).is_empty() && sets(&fake, id, 1).is_empty(), "nothing set");
        };
        let master = [(0, -10 * DB)];
        // min = max, min > max, silence and nothing above it.
        no_control(uac2_unit(0x0A, &master, &[(0, 0, DB)]), fixtures::q7_like());
        no_control(uac2_unit(0x0A, &master, &[(0, -10 * DB, DB)]), fixtures::q7_like());
        no_control(uac2_unit(0x0A, &master, &[(VOLUME_SILENCE, VOLUME_SILENCE, DB)]), fixtures::q7_like());
        // No subranges, a stalling unit, a CUR that can't be read.
        no_control(uac2_unit(0x0A, &master, &[]), fixtures::q7_like());
        no_control(Unit { stall: true, ..uac2_unit(0x0A, &master, &[(-60 * DB, 0, DB)]) }, fixtures::q7_like());
        // UAC 1.0: MAX refused; MIN above MAX.
        no_control(uac1_unit(2, &master, Some(-60 * DB), None, Some(DB)), fixtures::uac1_adaptive_dongle());
        no_control(uac1_unit(2, &master, Some(6 * DB), Some(0), Some(DB)), fixtures::uac1_adaptive_dongle());
        // A pair whose right channel stalls.
        no_control(uac2_unit(0x05, &[(1, 0)], &[(-60 * DB, 0, DB)]), fixtures::uac2_clock_selector());

        // A RES of 0 is 1/256 dB, not a refusal.
        let fake = Fake::with(|s| s.units = vec![uac1_unit(2, &master, Some(-60 * DB), Some(0), Some(0))]);
        let dac = UsbDac::with_transport(fake.clone(), &fixtures::uac1_adaptive_dongle(), Some(UsbSpeed::Full)).unwrap();
        assert_eq!(dac.volume(1, 1).unwrap().unwrap().scale().res, 1);
    }

    /// Looked at but never changed: nothing written back. The level found the first time is
    /// what goes back, however often the control is looked up again.
    #[test]
    fn given_back_only_if_changed() {
        let fake = Fake::with(|s| s.units = vec![uac2_unit(0x0A, &[(0, -20 * DB)], &[(-127 * DB, 0, DB)])]);
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        let v = dac.volume(1, 1).unwrap().unwrap();
        assert_eq!(v.get(), Ok(67));
        drop(dac);
        assert!(sets(&fake, 0x0A, 0).is_empty());

        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        dac.volume(1, 1).unwrap().unwrap().set(10).unwrap();
        let again = dac.volume(1, 3).unwrap().unwrap();
        again.set(90).unwrap();
        drop(dac);
        assert_eq!(sets(&fake, 0x0A, 0), [-54 * DB, -6 * DB, -20 * DB]);
    }

    /// Where a DAC stands that was put at full level, 100 % being 0 dB, and lost to a kill: the
    /// app starts again with only what is on disk.
    struct Killed {
        dir: std::path::PathBuf,
        fake: Fake,
    }

    impl Killed {
        fn new(name: &str, at: i16) -> Self {
            let dir = std::env::temp_dir().join(format!("hifi-killed-{name}-{}", std::process::id()));
            let _ = std::fs::remove_dir_all(&dir);
            let k = Self { dir, fake: Fake::with(|s| s.units = vec![uac2_unit(0x0A, &[(0, at)], &[(-127 * DB, 0, DB)])]) };
            let (mut f, dac) = k.run();
            assert!(f.hold(&at_full(), &dac.volume(1, 1).unwrap().unwrap(), None));
            // (No give-back: what a kill is.)
            std::mem::forget(dac);
            assert_eq!(k.level(), 0);
            k
        }

        fn keeper(&self) -> Keeper {
            let r = Raised::default();
            r.set_file(self.dir.join("usb-raised.json"));
            r.of(7, "m", &[(7, "m".into())])
        }

        /// A run of the app that wants the DAC at full volume, with the DAC opened.
        fn run(&self) -> (Fixed<super::Volume<Fake>>, UsbDac<Fake>) {
            let mut f = Fixed::default();
            let _ = f.set([at_full().id()].into(), |_| None, |_| None);
            let dac = open(&self.fake, &fixtures::q7_like(), UsbSpeed::High);
            dac.keep_levels(self.keeper());
            (f, dac)
        }

        fn level(&self) -> i16 {
            cur(&self.fake, 0x0A, 0)
        }
    }

    impl Drop for Killed {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.dir);
        }
    }

    fn at_full() -> Dac {
        Dac { usb_id: 7, name: "DAC".into(), model: "m".into() }
    }

    #[test]
    fn killed_at_full_level_it_is_still_given_back_as_first_found() {
        let k = Killed::new("reopen", -20 * DB);
        // Again, and again killed: our full level is never taken for the DAC's own.
        for _ in 0..2 {
            let (mut f, dac) = k.run();
            assert_eq!(k.level(), -20 * DB, "down as it is opened, before anything plays");
            assert!(f.hold(&at_full(), &dac.volume(1, 1).unwrap().unwrap(), None));
            assert_eq!(k.level(), 0);
            std::mem::forget(dac);
        }
        let (mut f, dac) = k.run();
        assert!(f.hold(&at_full(), &dac.volume(1, 1).unwrap().unwrap(), None));
        drop(dac);
        assert_eq!(k.level(), -20 * DB);
        assert!(!k.keeper().any(), "given back: nothing left to put right");
    }

    #[test]
    fn killed_at_full_level_and_let_go_with_no_level_remembered() {
        let k = Killed::new("let-go", -20 * DB);
        let (mut f, dac) = k.run();
        assert!(f.hold(&at_full(), &dac.volume(1, 1).unwrap().unwrap(), None));
        let _ = f.set(Default::default(), |_| None, |_| None);
        assert_eq!(k.level(), -20 * DB);
        // Let go before the app was started again: nothing puts it at full level, either.
        let k = Killed::new("let-go-before", -20 * DB);
        let (_, dac) = k.run();
        assert_eq!(dac.volume(1, 1).unwrap().unwrap().raw(), Ok(-20 * DB));
        drop(dac);
        assert_eq!(k.level(), -20 * DB);
    }

    #[test]
    fn standing_anywhere_else_after_a_kill_it_is_taken_as_found() {
        let k = Killed::new("elsewhere", -20 * DB);
        // Plugged in again, and up at a level of its own; or its knob was turned.
        k.fake.st().units[0].cur[0].1 = -40 * DB;
        k.fake.clear();
        let (mut f, dac) = k.run();
        assert!(sets(&k.fake, 0x0A, 0).is_empty() && !k.keeper().any());
        assert!(f.hold(&at_full(), &dac.volume(1, 1).unwrap().unwrap(), None));
        drop(dac);
        assert_eq!(k.level(), -40 * DB);
    }

    /// A DAC that takes no level until a stream runs goes down then.
    #[test]
    fn one_that_doesnt_go_down_at_once_is_asked_again() {
        let k = Killed::new("later", -20 * DB);
        k.fake.st().units[0].refuse_set = true;
        let (_, dac) = k.run();
        assert_eq!(k.level(), 0);
        k.fake.st().units[0].refuse_set = false;
        let v = dac.volume(1, 1).unwrap().unwrap();
        assert_eq!(k.level(), -20 * DB);
        // Once only: from here on its level is the listener's.
        v.set(100).unwrap();
        dac.volume(1, 2).unwrap().unwrap();
        assert_eq!(k.level(), 0);
        drop(dac);
        assert_eq!(k.level(), -20 * DB);

        // Wanted at full volume all the same: it stays there, and goes back to its own level.
        let k = Killed::new("later-held", -20 * DB);
        k.fake.st().units[0].refuse_set = true;
        let (mut f, dac) = k.run();
        let v = dac.volume(1, 1).unwrap().unwrap();
        assert!(f.hold(&at_full(), &v, None));
        k.fake.st().units[0].refuse_set = false;
        dac.volume(1, 2).unwrap().unwrap();
        assert_eq!(k.level(), 0, "no dip as the next track starts");
        let _ = f.set(Default::default(), |_| None, |_| None);
        assert_eq!(k.level(), -20 * DB);
    }

    /// One that didn't answer as a stream ran, either, is still looked for at the next.
    #[test]
    fn one_that_doesnt_answer_is_looked_for_again() {
        let k = Killed::new("mum", -20 * DB);
        k.fake.st().units[0].stall = true;
        let (_, dac) = k.run();
        assert!(dac.volume(1, 1).unwrap().is_none());
        k.fake.st().units[0].stall = false;
        assert!(dac.volume(1, 1).unwrap().is_some());
        assert_eq!(k.level(), -20 * DB);
        drop(dac);
        assert!(k.level() == -20 * DB && !k.keeper().any());
    }

    /// At full level by itself, and held there: we never write, so there is nothing to put right.
    #[test]
    fn at_full_level_by_itself_nothing_is_noted() {
        let k = Killed::new("own-full", -20 * DB);
        drop(k.run().1);
        k.fake.st().units[0].cur[0].1 = 0;
        let (mut f, dac) = k.run();
        assert!(f.hold(&at_full(), &dac.volume(1, 1).unwrap().unwrap(), None));
        assert!(!k.keeper().any());
        drop(dac);
        assert_eq!(k.level(), 0);
    }

    /// A DAC with a battery, unplugged while held at full level in the middle of a stream, with
    /// the app running on.
    struct Unplugged {
        raised: Raised,
        fake: Fake,
        fixed: Fixed<super::Volume<Fake>>,
    }

    impl Unplugged {
        fn new() -> Self {
            let fake = Fake::with(|s| s.units = vec![uac2_unit(0x0A, &[(0, -20 * DB)], &[(-127 * DB, 0, DB)])]);
            let mut u = Self { raised: Raised::default(), fake, fixed: Fixed::default() };
            let _ = u.fixed.set([at_full().id()].into(), |_| None, |_| None);
            let dac = u.plugged(7);
            assert!(u.hold(7, &dac));
            u.fake.st().gone = true;
            drop(dac);
            u.fixed.forget(7);
            u.fake.st().gone = false;
            assert_eq!(u.level(), 0);
            u
        }

        fn plugged(&self, usb_id: i32) -> UsbDac<Fake> {
            let dac = open(&self.fake, &fixtures::q7_like(), UsbSpeed::High);
            dac.keep_levels(self.raised.of(usb_id, "m", &[(usb_id, "m".into())]));
            dac
        }

        fn hold(&mut self, usb_id: i32, dac: &UsbDac<Fake>) -> bool {
            self.fixed.hold(&Dac { usb_id, ..at_full() }, &dac.volume(1, 1).unwrap().unwrap(), None)
        }

        fn level(&self) -> i16 {
            cur(&self.fake, 0x0A, 0)
        }
    }

    #[test]
    fn unplugged_at_full_level_and_back_at_it() {
        // Still wanted there: up again, and its own level is what is given back, once more too.
        let mut u = Unplugged::new();
        for id in [8, 9] {
            let dac = u.plugged(id);
            assert_eq!(u.level(), -20 * DB);
            assert!(u.hold(id, &dac));
            assert_eq!(u.level(), 0);
            drop(dac);
            assert_eq!(u.level(), -20 * DB);
        }
        // Let go while it plays, with no level remembered; or with one, and then given back.
        for remembered in [None, Some(50)] {
            let mut u = Unplugged::new();
            let dac = u.plugged(8);
            assert!(u.hold(8, &dac));
            let _ = u.fixed.set(Default::default(), |_| remembered, |_| None);
            assert_eq!(u.level(), if remembered.is_some() { -30 * DB } else { -20 * DB });
            drop(dac);
            assert_eq!(u.level(), -20 * DB);
        }
        // Let go while it was unplugged.
        let mut u = Unplugged::new();
        let _ = u.fixed.set(Default::default(), |_| None, |_| None);
        let dac = u.plugged(8);
        assert_eq!(dac.volume(1, 1).unwrap().unwrap().raw(), Ok(-20 * DB));
        drop(dac);
        assert_eq!(u.level(), -20 * DB);
        // Put right: at full level by itself from here on, it stays there.
        u.fake.st().units[0].cur[0].1 = 0;
        drop(u.plugged(9));
        assert_eq!(u.level(), 0);
    }

    #[test]
    fn unplugged_at_full_level_and_back_elsewhere() {
        for wanted in [true, false] {
            let mut u = Unplugged::new();
            u.fake.st().units[0].cur[0].1 = -40 * DB;
            u.fake.clear();
            let dac = u.plugged(8);
            assert!(sets(&u.fake, 0x0A, 0).is_empty());
            assert!(!u.raised.of(8, "m", &[(8, "m".into())]).any());
            if wanted {
                assert!(u.hold(8, &dac));
            }
            drop(dac);
            assert_eq!(u.level(), -40 * DB);
        }
    }

    /// Two DACs of one model: the one that stays plugged in stands at full level by itself, and
    /// is opened while the other, unplugged as it was held there, is away.
    #[test]
    fn one_of_two_back_after_the_other_at_full_level_by_itself_was_opened() {
        let dac_at = |at| Fake::with(|s| s.units = vec![uac2_unit(0x0A, &[(0, at)], &[(-127 * DB, 0, DB)])]);
        let (a, b) = (dac_at(-20 * DB), dac_at(0));
        let raised = Raised::default();
        let plugged = |fake: &Fake, id: i32, all: &[i32]| {
            let dac = open(fake, &fixtures::q7_like(), UsbSpeed::High);
            dac.keep_levels(raised.of(id, "m", &all.iter().map(|&i| (i, "m".into())).collect::<Vec<_>>()));
            dac
        };
        let mut f = Fixed::default();
        let _ = f.set([at_full().id()].into(), |_| None, |_| None);
        let dac = plugged(&a, 7, &[7, 8]);
        assert!(f.hold(&at_full(), &dac.volume(1, 1).unwrap().unwrap(), None));
        a.st().gone = true;
        drop(dac);
        f.forget(7);
        a.st().gone = false;

        let dac = plugged(&b, 8, &[8]);
        assert!(f.hold(&Dac { usb_id: 8, ..at_full() }, &dac.volume(1, 1).unwrap().unwrap(), None));
        drop(dac);
        assert_eq!(cur(&b, 0x0A, 0), 0, "left where it stood by itself");
        drop(plugged(&a, 9, &[8, 9]));
        assert_eq!(cur(&a, 0x0A, 0), -20 * DB, "back at its own level");
    }

    /// The levels are on disk before the DAC gets the first write to full level.
    #[test]
    fn noted_before_the_write() {
        let k = Killed::new("order", -20 * DB);
        let (mut f, dac) = k.run();
        drop(dac);
        assert!(!k.keeper().any());
        let (_, dac) = k.run();
        k.fake.st().units[0].refuse_set = true;
        assert!(!f.hold(&at_full(), &dac.volume(1, 1).unwrap().unwrap(), None));
        assert!(k.keeper().any() && k.level() == -20 * DB);
        // Not given back while it refuses: kept, for the next time.
        drop(dac);
        assert!(k.keeper().any());
    }

    /// One left without its driver by the kill goes back to the kernel at the level it had, also
    /// if nothing is played on it; one that wasn't left at full level is never taken for that.
    #[test]
    fn an_orphan_left_at_full_level_goes_down_first() {
        let k = Killed::new("orphan", -20 * DB);
        k.fake.clear();
        assert_eq!(give_back_orphan(k.fake.clone(), &fixtures::q7_like(), Some(UsbSpeed::High), k.keeper()), Ok(true));
        assert_eq!(k.level(), -20 * DB);
        assert!(!k.keeper().any());
        assert_eq!(k.fake.events()[k.fake.events().len() - 2..], [Ev::Attach(0), Ev::Attach(1)]);
        k.fake.clear();
        assert_eq!(give_back_orphan(k.fake.clone(), &fixtures::q7_like(), Some(UsbSpeed::High), k.keeper()), Ok(true));
        assert!(!k.fake.events().iter().any(|e| matches!(e, Ev::Claim(_))));
        // With a driver on it, someone has it: left alone.
        let k = Killed::new("driven", -20 * DB);
        k.fake.st().drivers = vec![(0, "snd-usb-audio".to_string())];
        assert_eq!(give_back_orphan(k.fake.clone(), &fixtures::q7_like(), Some(UsbSpeed::High), k.keeper()), Ok(false));
        assert!(k.level() == 0 && k.keeper().any());
    }

    /// A handle doesn't keep the DAC: dropping the `UsbDac` gives it back at once, and the
    /// handle then only says the device is gone. An unplugged DAC gets nothing written back.
    #[test]
    fn a_dead_handle() {
        let fake = Fake::with(|s| s.units = vec![uac2_unit(0x0A, &[(0, -20 * DB)], &[(-127 * DB, 0, DB)])]);
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        let v = dac.volume(1, 1).unwrap().unwrap();
        let kept = v.clone();
        v.set(40).unwrap();
        drop(dac);
        assert!(fake.events().contains(&Ev::Attach(0)), "given back with the handle alive");
        let n = fake.events().len();
        assert_eq!(kept.get(), Err(UsbAudioError::DeviceGone));
        assert_eq!(kept.set(80), Err(UsbAudioError::DeviceGone));
        assert_eq!(kept.raw(), Err(UsbAudioError::DeviceGone));
        assert_eq!(fake.events().len(), n, "nothing sent");

        // Unplugged: the handle finds out, and the level isn't written back.
        let fake = Fake::with(|s| s.units = vec![uac2_unit(0x0A, &[(0, -20 * DB)], &[(-127 * DB, 0, DB)])]);
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        let v = dac.volume(1, 1).unwrap().unwrap();
        v.set(40).unwrap();
        fake.st().gone = true;
        assert_eq!(v.get(), Err(UsbAudioError::DeviceGone));
        assert_eq!(v.set(50), Err(UsbAudioError::DeviceGone));
        drop(dac);
        assert_eq!(fake.st().gone_controls, 1, "only the first GET tried");
        assert_eq!(sets(&fake, 0x0A, 0), [-36 * DB]);
    }

    /// Set from another thread while a stream plays: it lands, and the stream plays on.
    #[test]
    fn set_while_streaming() {
        let fake = q7_fake(0x0005_8333);
        fake.st().units = vec![uac2_unit(0x0A, &[(0, -20 * DB)], &[(-127 * DB, 0, DB)])];
        let dac = open(&fake, &fixtures::q7_like(), UsbSpeed::High);
        let (errs, on_error) = errors();
        let stream = dac.start(want(44_100, 24), silence(), on_error).unwrap();
        let si = stream.info().clone();
        let v = dac.volume(si.interface, si.alt_setting).unwrap().unwrap();
        let t = std::thread::spawn(move || {
            for p in [10, 20, 30] {
                v.set(p).unwrap();
            }
            v.get()
        });
        assert_eq!(t.join().unwrap(), Ok(30));
        assert!(stream.is_running() && errs.lock().unwrap().is_empty());
        drop(stream);
        drop(dac);
        assert_eq!(sets(&fake, 0x0A, 0).last(), Some(&(-20 * DB)));
    }
}
