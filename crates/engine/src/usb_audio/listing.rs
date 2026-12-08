//! Listing the USB DACs our driver can play to, next to Android's own outputs (Android only;
//! built for the tests everywhere).
//!
//! Android's `AudioManager` and `UsbManager` each list a plugged-in DAC, and neither names the
//! other: this matches them up so the output list has exactly one entry per DAC, with the same
//! id whether our driver has opened it or not, holds it or has given it back, and whether
//! Android still lists it while we hold it (some phones do, others drop it). It also remembers
//! what our driver learned about a DAC model (its rates, its DoP rates), so the list is right
//! before the first playback the next time the DAC is plugged in: UAC 2.0 rates can only be
//! asked of the DAC with its interfaces taken from Android's driver. And the level the user
//! last set the DAC's own volume to through the app (see [`super::volume`]).

use std::collections::{HashMap, HashSet};
use std::path::PathBuf;

use serde::{Deserialize, Serialize};

use crate::rate::RateRange;

use super::dsd::{Heard, LayoutOverride, Trust};

/// An attached USB device with an audio interface, as UsbManager lists it (not opened).
#[derive(Debug, Clone, PartialEq, Default)]
pub struct UsbEntry {
    /// `UsbDevice.getDeviceId()`: stable while it stays attached, another one after a replug.
    pub usb_id: i32,
    pub vendor: u16,
    pub product: u16,
    /// We may open it without asking.
    pub permitted: bool,
    pub name: String,
    pub maker: String,
    /// `UsbDevice.getVersion()`: bcdDevice as "1.04" (the firmware's version, more or less).
    pub version: String,
    /// It has a playback stream: an AudioStreaming interface with an isochronous OUT endpoint
    /// (a DAC, not only a microphone or a MIDI device). Known without opening it.
    pub playback: bool,
}

impl UsbEntry {
    /// One line of `UsbAudio.list`: id, vendor, product, permitted, name, maker, version,
    /// playback, split by tabs. (A line without the later fields, from an older UsbAudio.kt,
    /// reads them as empty, and as no playback.)
    pub fn parse(line: &str) -> Option<Self> {
        let mut f = line.split('\t');
        let usb_id = f.next()?.parse().ok()?;
        let vendor = f.next()?.parse::<i32>().ok()? as u16;
        let product = f.next()?.parse::<i32>().ok()? as u16;
        let permitted = f.next()? == "1";
        let mut text = || f.next().unwrap_or("").trim().to_string();
        let (name, maker, version) = (text(), text(), text());
        let playback = f.next().is_some_and(|s| s.trim() == "1");
        Some(Self { usb_id, vendor, product, permitted, name, maker, version, playback })
    }

    /// What the DAC's capabilities are remembered under: the model and its firmware version.
    /// Not the serial number: Android only tells it once the user has allowed access, and that
    /// is asked again at every plug-in, after the list is first shown.
    pub fn model_key(&self) -> String {
        let id = format!("{:04x}:{:04x}", self.vendor, self.product);
        if self.version.is_empty() { id } else { format!("{id}:{}", self.version) }
    }
}

/// What we learned about an attached USB DAC; forgotten when it is unplugged.
#[derive(Debug, Clone, Default)]
pub struct Known {
    /// Android's name for it (its AudioDeviceInfo's), so the output keeps that name while we
    /// hold the DAC and Android lists it no more. The app keeps each output's settings under
    /// its name (`device_key.rs`), so it must not change.
    pub name: Option<String>,
    /// From our driver, once it opened the DAC since it was plugged in.
    pub caps: Option<Caps>,
    /// The native DSD stream our driver would send it (layout, alt), once it opened it; None
    /// where it offers none.
    pub native_profile: Option<super::dsd::DsdProfile>,
}

/// What our driver found a DAC plays.
#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
pub struct Caps {
    /// Stereo PCM rates, as (min, max) in Hz: a single rate has min = max.
    #[serde(default)]
    pub rates: Vec<(f64, f64)>,
    /// DSD rates it carries as DoP, in Hz.
    #[serde(default)]
    pub dop: Vec<u32>,
    /// DSD rates it carries natively (on its profile's raw alt), in Hz. Empty where native
    /// DSD isn't offered. (Not written when empty: a file stays as older versions wrote it.)
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub native: Vec<u32>,
    /// How sure we are of native DSD on it; None where it isn't offered.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub native_trust: Option<Trust>,
}

impl Caps {
    pub fn new(rates: &[RateRange], dop: &[u32]) -> Self {
        Self { rates: rates.iter().map(|r| (r.min, r.max)).collect(), dop: dop.to_vec(), native: Vec::new(), native_trust: None }
    }

    pub fn rate_ranges(&self) -> Vec<RateRange> {
        self.rates.iter().map(|&(min, max)| RateRange { min, max }).collect()
    }
}

fn norm(name: &str) -> String {
    name.trim().to_lowercase()
}

/// Which of Android's USB outputs (indices into `android`) is which UsbManager device: for
/// each of `usb`, the index of its output, if one is found.
///
/// Neither side names the other (Android's output carries an ALSA card number, UsbManager a
/// bus address), so they are matched by name, in this order:
/// 1. the name Android gave the DAC before (remembered while it stays attached);
/// 2. the same name, or one containing the other ("USB-Audio - FiiO Q7" and "FiiO Q7"), when
///    only one output fits;
/// 3. one device and one output left over: they are the same DAC (the usual case: one DAC).
///
/// A DAC we hold is matched the same way: some phones keep listing it while we hold it.
pub fn pair(android: &[String], usb: &[UsbEntry], known: &HashMap<i32, Known>) -> Vec<Option<usize>> {
    let mut out: Vec<Option<usize>> = vec![None; usb.len()];
    let mut taken = vec![false; android.len()];
    for (u, e) in usb.iter().enumerate() {
        let Some(name) = known.get(&e.usb_id).and_then(|k| k.name.as_deref()).map(norm) else { continue };
        if let Some(a) = (0..android.len()).find(|&a| !taken[a] && norm(&android[a]) == name) {
            out[u] = Some(a);
            taken[a] = true;
        }
    }
    for (u, e) in usb.iter().enumerate() {
        let name = norm(&e.name);
        if out[u].is_some() || name.len() < 3 {
            continue;
        }
        let fits: Vec<usize> = (0..android.len())
            .filter(|&a| !taken[a])
            .filter(|&a| {
                let n = norm(&android[a]);
                n.len() >= 3 && (n == name || n.contains(&name) || name.contains(&n))
            })
            .collect();
        if let [a] = fits[..] {
            out[u] = Some(a);
            taken[a] = true;
        }
    }
    let free_usb: Vec<usize> = (0..usb.len()).filter(|&u| out[u].is_none()).collect();
    let free_android: Vec<usize> = (0..android.len()).filter(|&a| !taken[a]).collect();
    if let ([u], [a]) = (&free_usb[..], &free_android[..]) {
        out[*u] = Some(*a);
    }
    out
}

/// One entry of the output list: an output of Android's, a DAC of UsbManager's, or both (the
/// same DAC).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Slot {
    /// Index into Android's outputs.
    pub android: Option<usize>,
    /// Index into UsbManager's DACs.
    pub usb: Option<usize>,
}

/// How long a DAC UsbManager lists must stay unmatched with any of Android's outputs before it
/// is listed on its own (see [`slots`]): Android takes a moment to list a DAC just plugged in
/// or just given back, and the DAC shouldn't flicker into the list meanwhile.
pub const UNPAIRED_SETTLE: std::time::Duration = std::time::Duration::from_secs(3);

/// The output list: each of Android's outputs (`android_usb[i]`: Android's name for it if it
/// is a USB one, else None), with the DAC it is when one pairs with it; then each DAC Android
/// doesn't list (any more) that we hold (`ours`), have opened since it was plugged in, or that
/// can play (`UsbEntry::playback`) and has gone unpaired for [`UNPAIRED_SETTLE`] (`settled`:
/// the caller keeps the time). The last is for a DAC Android has dropped from its list (some
/// phones do when a process that held it died, until it is replugged) and we may not repair:
/// our driver can still play it, after asking for access. Every DAC is in it at most once.
/// Also returns the pairs (DAC index, Android index), for remembering Android's names.
pub fn slots(
    android_usb: &[Option<String>],
    usb: &[UsbEntry],
    known: &HashMap<i32, Known>,
    ours: &HashSet<i32>,
    settled: &HashSet<i32>,
) -> (Vec<Slot>, Vec<(usize, usize)>) {
    let usb_outputs: Vec<usize> = (0..android_usb.len()).filter(|&i| android_usb[i].is_some()).collect();
    let names: Vec<String> = usb_outputs.iter().filter_map(|&i| android_usb[i].clone()).collect();
    let pairs: Vec<(usize, usize)> =
        pair(&names, usb, known).into_iter().enumerate().filter_map(|(u, a)| a.map(|a| (u, usb_outputs[a]))).collect();
    let mut out: Vec<Slot> =
        (0..android_usb.len()).map(|a| Slot { android: Some(a), usb: pairs.iter().find(|p| p.1 == a).map(|p| p.0) }).collect();
    for (u, e) in usb.iter().enumerate() {
        let paired = pairs.iter().any(|p| p.0 == u);
        let opened = known.get(&e.usb_id).is_some_and(|k| k.caps.is_some());
        let dropped = e.playback && settled.contains(&e.usb_id);
        if !paired && (ours.contains(&e.usb_id) || opened || dropped) {
            out.push(Slot { android: None, usb: Some(u) });
        }
    }
    (out, pairs)
}

/// The DACs of `unpaired_since` (since when each has gone unmatched with Android's outputs)
/// that have been for [`UNPAIRED_SETTLE`] by `now`: [`slots`]'s `settled`.
pub fn settled(unpaired_since: &HashMap<i32, std::time::Instant>, now: std::time::Instant) -> HashSet<i32> {
    unpaired_since.iter().filter(|(_, t)| now.saturating_duration_since(**t) >= UNPAIRED_SETTLE).map(|(id, _)| *id).collect()
}

/// Keep `unpaired_since` up to date after a listing: a DAC that paired, or that UsbManager
/// lists no more, is forgotten; one unpaired is noted from `now` unless it was already.
pub fn note_unpaired(
    unpaired_since: &mut HashMap<i32, std::time::Instant>,
    usb: &[UsbEntry],
    pairs: &[(usize, usize)],
    now: std::time::Instant,
) {
    let unpaired: HashSet<i32> = (0..usb.len()).filter(|u| !pairs.iter().any(|p| p.0 == *u)).map(|u| usb[u].usb_id).collect();
    unpaired_since.retain(|id, _| unpaired.contains(id));
    for id in unpaired {
        unpaired_since.entry(id).or_insert(now);
    }
}

/// The output id of a DAC our driver can play to: its UsbManager device id, negated. Android's
/// ids are positive, and Android's id for the DAC comes and goes as we take it and give it
/// back, while the output must stay the same one.
pub fn direct_id(usb_id: i32) -> i32 {
    -usb_id.max(1)
}

/// The output's uid: the DAC model ([`UsbEntry::model_key`]), not its UsbManager device id,
/// which changes every time the DAC is plugged in. So the output the user picked, and what was
/// playing on it, are the same output again after a replug. A second attached DAC of the same
/// model (`attached`: every DAC UsbManager lists) adds its device id.
pub fn stable_uid(e: &UsbEntry, attached: &[UsbEntry]) -> String {
    let key = e.model_key();
    let first = attached.iter().filter(|o| o.model_key() == key).map(|o| o.usb_id).min();
    if first.is_none_or(|id| id == e.usb_id) { format!("android:usb:{key}") } else { format!("android:usb:{key}#{}", e.usb_id) }
}

/// What is remembered of one DAC model: one entry of the file, `{"rates": …, "dop": …,
/// "volume": 40}`, or `"software_volume": 40` for a DAC with no volume of its own. Files from
/// before the volumes have neither (and older versions of the app read this one, ignoring
/// them).
#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
struct Model {
    #[serde(flatten)]
    caps: Caps,
    /// The level, in percent, the user last set the DAC's own volume to through the app.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    volume: Option<u32>,
    /// The level, in percent, the user last set the app's own volume to for this model, which
    /// has none of its own on the path we play (see [`super::volume::software_gain`]). Apart
    /// from `volume`: the two scales are not the same level, and a model keeps whichever it
    /// was given.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    software_volume: Option<u32>,
    /// What we learned of the model's native DSD.
    #[serde(default, skip_serializing_if = "DsdMemory::is_empty")]
    dsd: DsdMemory,
}

/// What we learned of a model's native DSD, beyond what its descriptors and our table say.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct DsdMemory {
    /// The listener's answer to the one-time check, with the layout and alt it was about.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub heard: Option<Heard>,
    /// Native rates (DSD Hz) the DAC refused when set: they go to PCM.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub refused: Vec<u32>,
    /// A layout set for the model by hand, over the table and the heuristic.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub layout_override: Option<LayoutOverride>,
}

impl DsdMemory {
    fn is_empty(&self) -> bool {
        *self == Self::default()
    }
}

/// What our driver learned of each DAC model, kept in a small JSON file of the app's.
#[derive(Debug, Default)]
pub struct Memory {
    file: Option<PathBuf>,
    loaded: bool,
    by_model: HashMap<String, Model>,
    /// A volume level changed since the file was last written (see [`Memory::save`]).
    dirty: bool,
}

impl Memory {
    /// Keep it in `file` (read at the first look).
    pub fn set_file(&mut self, file: PathBuf) {
        self.file = Some(file);
        self.loaded = false;
    }

    fn load(&mut self) {
        if !self.loaded {
            self.loaded = true;
            if let Some(m) = self.file.as_deref().and_then(crate::store::load_json::<HashMap<String, Model>>) {
                self.by_model = m;
            }
        }
    }

    fn write(&mut self) {
        self.dirty = false;
        if let Some(f) = &self.file
            && let Err(e) = crate::store::save_json(f, &self.by_model)
        {
            log::warn!("USB direct: can't save {}: {e}", f.display());
        }
    }

    /// The model's rates, if our driver ever found them (a model only known for its volume has
    /// none to show).
    pub fn get(&mut self, model_key: &str) -> Option<Caps> {
        self.load();
        self.by_model.get(model_key).map(|m| m.caps.clone()).filter(|c| !c.rates.is_empty())
    }

    /// Remember `caps` for `model_key`; written out when they changed.
    pub fn learn(&mut self, model_key: &str, caps: Caps) {
        self.load();
        let m = self.by_model.entry(model_key.to_string()).or_default();
        if m.caps == caps {
            return;
        }
        m.caps = caps;
        self.write();
    }

    /// The level the user last set the model's own volume to, in percent.
    pub fn volume(&mut self, model_key: &str) -> Option<u32> {
        self.load();
        self.by_model.get(model_key).and_then(|m| m.volume)
    }

    /// Remember `percent` as the model's volume level. Not written out yet (a held key sets
    /// it many times a second): [`Memory::save`] does. True if it changed.
    pub fn set_volume(&mut self, model_key: &str, percent: u32) -> bool {
        self.load();
        let m = self.by_model.entry(model_key.to_string()).or_default();
        if m.volume == Some(percent) {
            return false;
        }
        m.volume = Some(percent);
        self.dirty = true;
        true
    }

    /// The level the user last set the app's own volume to for the model, in percent.
    pub fn software_volume(&mut self, model_key: &str) -> Option<u32> {
        self.load();
        self.by_model.get(model_key).and_then(|m| m.software_volume)
    }

    /// Remember `percent` as the app's own volume for the model, as [`Memory::set_volume`]
    /// does the DAC's own. True if it changed.
    pub fn set_software_volume(&mut self, model_key: &str, percent: u32) -> bool {
        self.load();
        let m = self.by_model.entry(model_key.to_string()).or_default();
        if m.software_volume == Some(percent) {
            return false;
        }
        m.software_volume = Some(percent);
        self.dirty = true;
        true
    }

    /// What we learned of the model's native DSD.
    pub fn dsd(&mut self, model_key: &str) -> DsdMemory {
        self.load();
        self.by_model.get(model_key).map(|m| m.dsd.clone()).unwrap_or_default()
    }

    /// Remember the listener's answer to the check for the model; written out at once.
    pub fn set_heard(&mut self, model_key: &str, heard: Heard) {
        self.load();
        let m = self.by_model.entry(model_key.to_string()).or_default();
        if m.dsd.heard != Some(heard) {
            m.dsd.heard = Some(heard);
            self.write();
        }
    }

    /// Remember that the model refused native DSD at `dsd_hz`; written out at once.
    pub fn refuse_native(&mut self, model_key: &str, dsd_hz: u32) {
        self.load();
        let m = self.by_model.entry(model_key.to_string()).or_default();
        if !m.dsd.refused.contains(&dsd_hz) {
            m.dsd.refused.push(dsd_hz);
            m.dsd.refused.sort_unstable();
            self.write();
        }
    }

    /// Write out a volume level changed since the last write, if any.
    pub fn save(&mut self) {
        if self.dirty {
            self.write();
        }
    }
}

/// The driver's rates and DoP rates to show for a DAC: what it found since this plug-in, else
/// what it found for the model before. None for a DAC that plays through Android until it is
/// plugged in again (`refused`), and for a model it has never opened.
pub fn driver_caps(e: &UsbEntry, known: Option<&Known>, memory: &mut Memory, refused: bool) -> Option<Caps> {
    if refused {
        return None;
    }
    known.and_then(|k| k.caps.clone()).or_else(|| memory.get(&e.model_key()))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn q7(usb_id: i32) -> UsbEntry {
        UsbEntry::parse(&format!("{usb_id}\t10610\t71\t0\tFiiO Q7\tFiiO\t1.04\t1")).unwrap()
    }

    /// A USB microphone: an audio device with no playback stream.
    fn mic(usb_id: i32) -> UsbEntry {
        UsbEntry::parse(&format!("{usb_id}\t1234\t5\t1\tUSB Mic\tMaker\t1.00\t0")).unwrap()
    }

    fn caps() -> Caps {
        Caps::new(&[RateRange::exact(44_100.0), RateRange::exact(768_000.0)], &[2_822_400, 5_644_800, 11_289_600])
    }

    #[test]
    fn list_lines() {
        let e = q7(1002);
        assert_eq!((e.usb_id, e.vendor, e.product, e.permitted, e.playback), (1002, 0x2972, 0x0047, false, true));
        assert_eq!((e.name.as_str(), e.maker.as_str(), e.model_key()), ("FiiO Q7", "FiiO", "2972:0047:1.04".to_string()));
        assert!(!mic(3).playback);
        // A line without the version or the playback flag (older UsbAudio.kt) still reads.
        let old = UsbEntry::parse("7\t1\t2\t1\tDAC\tMaker").unwrap();
        assert_eq!((old.permitted, old.version.as_str(), old.model_key(), old.playback), (true, "", "0001:0002".to_string(), false));
        let no_flag = UsbEntry::parse("7\t1\t2\t1\tDAC\tMaker\t1.00").unwrap();
        assert_eq!((no_flag.version.as_str(), no_flag.playback), ("1.00", false));
        assert_eq!(UsbEntry::parse("x\t1\t2\t1"), None);
    }

    /// One DAC, every state it goes through: always exactly one entry, with id −(device id).
    #[test]
    fn one_entry_per_dac_in_every_state() {
        let usb = [q7(1002)];
        let speaker: Option<String> = None;
        let speaker_only = [None::<String>];
        let android_q7 = Some("USB-Audio - FiiO Q7".to_string());
        let mut known: HashMap<i32, Known> = HashMap::new();
        let none = HashSet::new();
        let held = HashSet::from([1002]);
        let usb_entries = |slots: &[Slot]| slots.iter().filter(|s| s.usb == Some(0)).count();

        // Plugged in, not opened: Android lists it, paired by name.
        let (s, pairs) = slots(&[speaker.clone(), android_q7.clone()], &usb, &known, &none, &none);
        assert_eq!(s, [Slot { android: Some(0), usb: None }, Slot { android: Some(1), usb: Some(0) }]);
        assert_eq!(pairs, [(0, 1)]);
        known.entry(1002).or_default().name = android_q7.clone();
        // (However long it has been unpaired before: no second entry.)
        let (s, _) = slots(&[speaker.clone(), android_q7.clone()], &usb, &known, &none, &held);
        assert_eq!((s.len(), usb_entries(&s)), (2, 1));

        // We hold it, and this phone still lists Android's entry: still one, paired.
        known.get_mut(&1002).unwrap().caps = Some(caps());
        let (s, _) = slots(&[speaker.clone(), android_q7.clone()], &usb, &known, &held, &none);
        assert_eq!(s, [Slot { android: Some(0), usb: None }, Slot { android: Some(1), usb: Some(0) }]);

        // We hold it and Android dropped it: listed from our own records.
        let (s, _) = slots(&speaker_only, &usb, &known, &held, &none);
        assert_eq!(s, [Slot { android: Some(0), usb: None }, Slot { android: None, usb: Some(0) }]);

        // Given back, Android not listing it yet: still there (opened since plug-in).
        let (s, _) = slots(&speaker_only, &usb, &known, &none, &none);
        assert_eq!(usb_entries(&s), 1);
        // Given back, listed again: paired by the remembered name.
        let (s, _) = slots(&[speaker.clone(), android_q7.clone()], &usb, &known, &none, &none);
        assert_eq!((s.len(), usb_entries(&s)), (2, 1));
        assert_eq!(direct_id(usb[0].usb_id), -1002);
    }

    /// A DAC Android has dropped (and we have never opened since it was plugged in) is listed
    /// on its own once it has stayed unpaired for 3 s; a device with no playback stream never
    /// is, and neither gets a second entry once Android lists it.
    #[test]
    fn a_dropped_dac_is_listed_after_three_seconds() {
        use std::time::{Duration, Instant};
        let usb = [q7(1002), mic(1003)];
        let speaker_only = [None::<String>];
        let known = HashMap::new();
        let none = HashSet::new();
        let t0 = Instant::now();
        let mut since = HashMap::new();

        // First look: both unpaired, neither listed yet, both noted.
        let (s, pairs) = slots(&speaker_only, &usb, &known, &none, &settled(&since, t0));
        assert_eq!(s, [Slot { android: Some(0), usb: None }]);
        note_unpaired(&mut since, &usb, &pairs, t0);
        assert_eq!(since.len(), 2);

        // 2.9 s on: still not; 3 s on: the DAC is, the microphone never.
        let early = settled(&since, t0 + Duration::from_millis(2900));
        assert!(early.is_empty());
        let (s, pairs) = slots(&speaker_only, &usb, &known, &none, &early);
        assert_eq!(s.len(), 1);
        note_unpaired(&mut since, &usb, &pairs, t0 + Duration::from_millis(2900));
        assert_eq!(since.get(&1002), Some(&t0), "the first time it was seen unpaired counts");
        let later = settled(&since, t0 + UNPAIRED_SETTLE);
        assert_eq!(later, HashSet::from([1002, 1003]));
        let (s, _) = slots(&speaker_only, &usb, &known, &none, &later);
        assert_eq!(s, [Slot { android: Some(0), usb: None }, Slot { android: None, usb: Some(0) }]);

        // Android lists it again: paired, one entry, and forgotten as unpaired. The microphone
        // stays unpaired (it plays nothing) and still isn't listed.
        let android = [None, Some("FiiO Q7".to_string())];
        let (s, pairs) = slots(&android, &usb, &known, &none, &later);
        assert_eq!(s, [Slot { android: Some(0), usb: None }, Slot { android: Some(1), usb: Some(0) }]);
        note_unpaired(&mut since, &usb, &pairs, t0 + Duration::from_secs(4));
        assert_eq!(since.keys().copied().collect::<Vec<_>>(), [1003]);

        // Unplugged: forgotten.
        note_unpaired(&mut since, &[], &[], t0 + Duration::from_secs(5));
        assert!(since.is_empty());
    }

    /// Unplugged and plugged in again, the DAC gets another device id (and output id) but
    /// keeps its uid: the output picked and the track on it find it again.
    #[test]
    fn uid_survives_a_replug() {
        let before = q7(1002);
        let after = q7(1003);
        assert_eq!(stable_uid(&before, std::slice::from_ref(&before)), "android:usb:2972:0047:1.04");
        assert_eq!(stable_uid(&after, std::slice::from_ref(&after)), stable_uid(&before, std::slice::from_ref(&before)));
        assert_ne!(direct_id(before.usb_id), direct_id(after.usb_id));
        // Two of the same model: the second one is told apart by its device id.
        let both = [q7(7), q7(5)];
        assert_eq!(stable_uid(&both[1], &both), "android:usb:2972:0047:1.04");
        assert_eq!(stable_uid(&both[0], &both), "android:usb:2972:0047:1.04#7");
        // Another firmware is another model.
        let newer = UsbEntry { version: "1.10".into(), ..q7(8) };
        assert_eq!(stable_uid(&newer, &[q7(5), newer.clone()]), "android:usb:2972:0047:1.10");
    }

    #[test]
    fn pairing_rules() {
        let known = HashMap::new();
        // Name containment, then one-and-one.
        let usb = [q7(5), UsbEntry { usb_id: 6, name: "Dongle".into(), ..q7(6) }];
        let android = ["USB-Audio - FiiO Q7".to_string(), "USB Audio Device".to_string()];
        assert_eq!(pair(&android, &usb, &known), [Some(0), Some(1)]);
        // Two of the same name: neither by name, nor one-and-one.
        let android = ["FiiO Q7".to_string(), "FiiO Q7".to_string()];
        let usb = [q7(5), q7(6)];
        assert_eq!(pair(&android, &usb, &known), [None, None]);
        // The remembered name settles it.
        let known = HashMap::from([(6, Known { name: Some("fiio q7".into()), ..Default::default() })]);
        assert_eq!(pair(&android, &usb, &known)[1], Some(0));
    }

    #[test]
    fn memory_survives_a_restart() {
        let dir = std::env::temp_dir().join(format!("hifi-usb-memory-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let file = dir.join("usb-dacs.json");
        let e = q7(9);
        let mut m = Memory::default();
        m.set_file(file.clone());
        assert_eq!(driver_caps(&e, None, &mut m, false), None);
        m.learn(&e.model_key(), caps());
        assert!(file.exists());

        // Plugged in again, another run of the app: known from the model, before any open.
        let mut m = Memory::default();
        m.set_file(file);
        let replugged = q7(12);
        assert_eq!(driver_caps(&replugged, None, &mut m, false), Some(caps()));
        assert_eq!(driver_caps(&replugged, None, &mut m, true), None, "plays through Android");
        // Another firmware: not the same.
        let newer = UsbEntry { version: "1.10".into(), ..q7(13) };
        assert_eq!(driver_caps(&newer, None, &mut m, false), None);
        // What this plug-in's open found wins.
        let fresh = Caps::new(&[RateRange::exact(48_000.0)], &[]);
        let k = Known { caps: Some(fresh.clone()), ..Default::default() };
        assert_eq!(driver_caps(&replugged, Some(&k), &mut m, false), Some(fresh));
        assert_eq!(caps().rate_ranges().last().map(|r| r.max), Some(768_000.0));
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// The volume level per model: kept apart from the rates, written only by `save`, and a
    /// file from before it still reads (and keeps its rates).
    #[test]
    fn volume_per_model() {
        let dir = std::env::temp_dir().join(format!("hifi-usb-volume-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let file = dir.join("usb-dacs.json");
        std::fs::create_dir_all(&dir).unwrap();
        // As the app wrote it before the volume.
        std::fs::write(&file, r#"{"2972:0047:1.04":{"rates":[[44100.0,44100.0],[768000.0,768000.0]],"dop":[2822400,5644800,11289600]}}"#).unwrap();
        let q7 = q7(1).model_key();
        let mut m = Memory::default();
        m.set_file(file.clone());
        assert_eq!((m.get(&q7), m.volume(&q7)), (Some(caps()), None));

        assert!(m.set_volume(&q7, 40));
        assert!(!m.set_volume(&q7, 40), "unchanged");
        let read = || std::fs::read_to_string(&file).unwrap();
        assert!(!read().contains("volume"), "not written on every change");
        m.save();
        assert!(read().contains(r#""volume":40"#));
        // Learning the rates again keeps the level, and the level the rates.
        m.learn(&q7, caps());
        m.set_volume(&q7, 35);
        m.save();
        let mut again = Memory::default();
        again.set_file(file.clone());
        assert_eq!((again.get(&q7), again.volume(&q7)), (Some(caps()), Some(35)));

        // The app's own volume, for a model without one, is kept apart from the DAC's.
        assert_eq!(again.software_volume(&q7), None);
        assert!(again.set_software_volume(&q7, 60));
        assert!(!again.set_software_volume(&q7, 60), "unchanged");
        again.save();
        assert!(read().contains(r#""software_volume":60"#));
        let mut both = Memory::default();
        both.set_file(file.clone());
        assert_eq!((both.volume(&q7), both.software_volume(&q7)), (Some(35), Some(60)));

        // A model known only for its volume shows no rates.
        again.set_volume("1209:0001", 50);
        again.save();
        let mut third = Memory::default();
        third.set_file(file);
        assert_eq!((third.get("1209:0001"), third.volume("1209:0001")), (None, Some(50)));
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// Pins the file as today's app writes it, before native DSD adds to it: a model with every
    /// field written exactly so, and read back unchanged. Older and newer app versions share
    /// this file, so a field may be added only in a way this keeps passing.
    #[test]
    fn todays_file_is_pinned() {
        let dir = std::env::temp_dir().join(format!("hifi-usb-pin-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let file = dir.join("usb-dacs.json");
        std::fs::create_dir_all(&dir).unwrap();
        let q7 = q7(1).model_key();
        let mut m = Memory::default();
        m.set_file(file.clone());
        m.learn(&q7, caps());
        m.set_volume(&q7, 40);
        m.set_software_volume("1209:0001", 60);
        m.save();
        let today = std::fs::read_to_string(&file).unwrap();
        let parsed: serde_json::Value = serde_json::from_str(&today).unwrap();
        assert_eq!(
            parsed,
            serde_json::json!({
                "2972:0047:1.04": {"rates": [[44100.0, 44100.0], [768000.0, 768000.0]], "dop": [2822400, 5644800, 11289600], "volume": 40},
                "1209:0001": {"rates": [], "dop": [], "software_volume": 60}
            })
        );
        let mut again = Memory::default();
        again.set_file(file.clone());
        assert_eq!((again.get(&q7), again.volume(&q7), again.software_volume("1209:0001")), (Some(caps()), Some(40), Some(60)));
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// What we learn of native DSD goes in the same file, read back as written, and a model
    /// without any is written as before.
    #[test]
    fn native_facts_are_kept() {
        use crate::usb_audio::dsd::{Answer, DsdLayout};
        let dir = std::env::temp_dir().join(format!("hifi-usb-native-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        let file = dir.join("usb-dacs.json");
        std::fs::create_dir_all(&dir).unwrap();
        let q7 = q7(1).model_key();
        let heard = Heard { answer: Answer::Clean, layout: DsdLayout::U32_BE, interface: 1, alt_setting: 3 };
        let mut m = Memory::default();
        m.set_file(file.clone());
        let caps = Caps { native: vec![2_822_400, 5_644_800], native_trust: Some(Trust::Confirmed), ..caps() };
        m.learn(&q7, caps.clone());
        m.set_heard(&q7, heard);
        m.refuse_native(&q7, 22_579_200);
        m.refuse_native(&q7, 11_289_600);
        m.learn("1209:0001", super::tests::caps());
        let mut again = Memory::default();
        again.set_file(file.clone());
        assert_eq!(again.get(&q7), Some(caps));
        assert_eq!(again.dsd(&q7), DsdMemory { heard: Some(heard), refused: vec![11_289_600, 22_579_200], layout_override: None });
        assert_eq!(again.dsd("1209:0001"), DsdMemory::default());
        let written: serde_json::Value = serde_json::from_str(&std::fs::read_to_string(&file).unwrap()).unwrap();
        assert_eq!(written["1209:0001"], serde_json::json!({"rates": [[44100.0, 44100.0], [768000.0, 768000.0]], "dop": [2822400, 5644800, 11289600]}));
        assert_eq!(written[q7.as_str()]["native_trust"], "Confirmed");
        let _ = std::fs::remove_dir_all(&dir);
    }
}
