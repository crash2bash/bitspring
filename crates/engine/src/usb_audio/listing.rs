//! Listing the USB DACs our driver can play to, next to Android's own outputs (Android only;
//! built for the tests everywhere).
//!
//! Android's `AudioManager` and `UsbManager` each list a plugged-in DAC, and neither names the
//! other: this matches them up so the output list has exactly one entry per DAC, with the same
//! id whether our driver has opened it or not, holds it or has given it back, and whether
//! Android still lists it while we hold it (some phones do, others drop it). It also remembers
//! what our driver learned about a DAC model (its rates, its DoP rates), so the list is right
//! before the first playback the next time the DAC is plugged in: UAC 2.0 rates can only be
//! asked of the DAC with its interfaces taken from Android's driver.

use std::collections::{HashMap, HashSet};
use std::path::PathBuf;

use serde::{Deserialize, Serialize};

use crate::rate::RateRange;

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
}

impl UsbEntry {
    /// One line of `UsbAudio.list`: id, vendor, product, permitted, name, maker, version, split
    /// by tabs.
    pub fn parse(line: &str) -> Option<Self> {
        let mut f = line.split('\t');
        let usb_id = f.next()?.parse().ok()?;
        let vendor = f.next()?.parse::<i32>().ok()? as u16;
        let product = f.next()?.parse::<i32>().ok()? as u16;
        let permitted = f.next()? == "1";
        let mut text = || f.next().unwrap_or("").trim().to_string();
        let (name, maker, version) = (text(), text(), text());
        Some(Self { usb_id, vendor, product, permitted, name, maker, version })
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
}

/// What our driver found a DAC plays.
#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
pub struct Caps {
    /// Stereo PCM rates, as (min, max) in Hz: a single rate has min = max.
    pub rates: Vec<(f64, f64)>,
    /// DSD rates it carries as DoP, in Hz.
    pub dop: Vec<u32>,
}

impl Caps {
    pub fn new(rates: &[RateRange], dop: &[u32]) -> Self {
        Self { rates: rates.iter().map(|r| (r.min, r.max)).collect(), dop: dop.to_vec() }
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

/// The output list: each of Android's outputs (`android_usb[i]`: Android's name for it if it
/// is a USB one, else None), with the DAC it is when one pairs with it; then each DAC Android
/// doesn't list (any more) that we hold (`ours`) or have opened since it was plugged in.
/// Every DAC is in it at most once. Also returns the pairs (DAC index, Android index), for
/// remembering Android's names.
pub fn slots(
    android_usb: &[Option<String>],
    usb: &[UsbEntry],
    known: &HashMap<i32, Known>,
    ours: &HashSet<i32>,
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
        if !paired && (ours.contains(&e.usb_id) || opened) {
            out.push(Slot { android: None, usb: Some(u) });
        }
    }
    (out, pairs)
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

/// What our driver learned of each DAC model, kept in a small JSON file of the app's.
#[derive(Debug, Default)]
pub struct Memory {
    file: Option<PathBuf>,
    loaded: bool,
    by_model: HashMap<String, Caps>,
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
            if let Some(m) = self.file.as_deref().and_then(crate::store::load_json::<HashMap<String, Caps>>) {
                self.by_model = m;
            }
        }
    }

    pub fn get(&mut self, model_key: &str) -> Option<Caps> {
        self.load();
        self.by_model.get(model_key).cloned()
    }

    /// Remember `caps` for `model_key`; written out when they changed.
    pub fn learn(&mut self, model_key: &str, caps: Caps) {
        self.load();
        if self.by_model.get(model_key) == Some(&caps) {
            return;
        }
        self.by_model.insert(model_key.to_string(), caps);
        if let Some(f) = &self.file
            && let Err(e) = crate::store::save_json(f, &self.by_model)
        {
            log::warn!("USB direct: can't save {}: {e}", f.display());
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
        UsbEntry::parse(&format!("{usb_id}\t10610\t71\t0\tFiiO Q7\tFiiO\t1.04")).unwrap()
    }

    fn caps() -> Caps {
        Caps::new(&[RateRange::exact(44_100.0), RateRange::exact(768_000.0)], &[2_822_400, 5_644_800, 11_289_600])
    }

    #[test]
    fn list_lines() {
        let e = q7(1002);
        assert_eq!((e.usb_id, e.vendor, e.product, e.permitted), (1002, 0x2972, 0x0047, false));
        assert_eq!((e.name.as_str(), e.maker.as_str(), e.model_key()), ("FiiO Q7", "FiiO", "2972:0047:1.04".to_string()));
        // A line without the version (older UsbAudio.kt) still reads.
        let old = UsbEntry::parse("7\t1\t2\t1\tDAC\tMaker").unwrap();
        assert_eq!((old.permitted, old.version.as_str(), old.model_key()), (true, "", "0001:0002".to_string()));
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
        let (s, pairs) = slots(&[speaker.clone(), android_q7.clone()], &usb, &known, &none);
        assert_eq!(s, [Slot { android: Some(0), usb: None }, Slot { android: Some(1), usb: Some(0) }]);
        assert_eq!(pairs, [(0, 1)]);
        known.entry(1002).or_default().name = android_q7.clone();

        // We hold it, and this phone still lists Android's entry: still one, paired.
        known.get_mut(&1002).unwrap().caps = Some(caps());
        let (s, _) = slots(&[speaker.clone(), android_q7.clone()], &usb, &known, &held);
        assert_eq!(s, [Slot { android: Some(0), usb: None }, Slot { android: Some(1), usb: Some(0) }]);

        // We hold it and Android dropped it: listed from our own records.
        let (s, _) = slots(&speaker_only, &usb, &known, &held);
        assert_eq!(s, [Slot { android: Some(0), usb: None }, Slot { android: None, usb: Some(0) }]);

        // Given back, Android not listing it yet: still there (opened since plug-in).
        let (s, _) = slots(&speaker_only, &usb, &known, &none);
        assert_eq!(usb_entries(&s), 1);
        // Given back, listed again: paired by the remembered name.
        let (s, _) = slots(&[speaker.clone(), android_q7.clone()], &usb, &known, &none);
        assert_eq!((s.len(), usb_entries(&s)), (2, 1));
        assert_eq!(direct_id(usb[0].usb_id), -1002);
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
        let known = HashMap::from([(6, Known { name: Some("fiio q7".into()), caps: None })]);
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
        let k = Known { name: None, caps: Some(fresh.clone()) };
        assert_eq!(driver_caps(&replugged, Some(&k), &mut m, false), Some(fresh));
        assert_eq!(caps().rate_ranges().last().map(|r| r.max), Some(768_000.0));
        let _ = std::fs::remove_dir_all(&dir);
    }
}
