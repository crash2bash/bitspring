//! What Linux' kernel tells of the sound cards without any of them being opened: which are there
//! (`/proc/asound`), when that changes (`/dev/snd`), what a USB card takes, and what a write to
//! one that failed means. Opening a card to see is no small thing: PipeWire looks a new one over
//! by opening it, just as it is plugged in, and does without what someone else has open.
//!
//! (Read as text and as bytes, so all of it is tested on every system. `linux_out.rs` plays.)

use std::io;
use std::path::Path;

/// Where the kernel lists the cards.
#[cfg(target_os = "linux")]
pub(crate) const CARDS: &str = "/proc/asound";

/// The uid of an output: device `dev` of the card with the id string `card`.
pub(crate) fn uid(card: &str, dev: u32) -> String {
    format!("alsa:{card}:{dev}")
}

/// The uids of the outputs the cards in `cards` have, in the cards' order. No list at all: no
/// card yet, as in a computer with no sound of its own before the first DAC is plugged in.
pub(crate) fn outputs(cards: &Path) -> io::Result<Vec<String>> {
    let list = match std::fs::read_to_string(cards.join("pcm")) {
        Ok(list) => list,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(e) => return Err(e),
    };
    let outputs = playback_devices(&list).filter_map(|(card, dev)| {
        // (Gone since the list was read: not there.)
        let id = std::fs::read_to_string(cards.join(format!("card{card}/id"))).ok()?;
        Some(uid(id.trim(), dev))
    });
    Ok(outputs.collect())
}

/// The devices of `/proc/asound/pcm` that play: the card's number, and the device's on it.
fn playback_devices(list: &str) -> impl Iterator<Item = (u32, u32)> {
    // "01-00: USB Audio : USB Audio : playback 1 : capture 1"
    list.lines().filter_map(|line| {
        let (numbers, about) = line.split_once(": ")?;
        let (card, dev) = numbers.split_once('-')?;
        if !about.split(" : ").skip(1).any(|part| part.starts_with("playback ")) {
            return None;
        }
        Some((card.trim().parse().ok()?, dev.trim().parse().ok()?))
    })
}

/// The card with the id string `card` is plugged in. (No list at all says nothing.)
pub(crate) fn card_there(cards: &Path, card: &str) -> bool {
    // (Each card's folder has a link under its id.)
    cards.join(card).exists() || !cards.join("cards").exists()
}

/// What a card's device can do.
#[derive(Debug, Clone, PartialEq)]
pub(crate) struct Caps {
    pub rates: Vec<u32>,
    pub max_channels: u32,
    /// An integer format of 24 bits or more exists (needed for DoP).
    pub wide_int: bool,
}

/// A USB card's device as the kernel lists it (`/proc/asound/cardN/streamD`), with those of
/// `rates` it runs at. None when they aren't in it one by one (a card that takes any rate).
pub(crate) fn usb_caps(list: &str, rates: &[u32]) -> Option<Caps> {
    // Only the "Playback:" part: capture interfaces come after it.
    let playback = list.split("Capture:").next()?;
    let mut caps = Caps { rates: Vec::new(), max_channels: 2, wide_int: false };
    for line in playback.lines().map(str::trim) {
        if let Some(list) = line.strip_prefix("Rates:") {
            for r in list.split(',').filter_map(|r| r.trim().parse::<u32>().ok()) {
                if rates.contains(&r) && !caps.rates.contains(&r) {
                    caps.rates.push(r);
                }
            }
        } else if let Some(c) = line.strip_prefix("Channels:") {
            caps.max_channels = caps.max_channels.max(c.trim().parse().unwrap_or(2));
        } else if let Some(f) = line.strip_prefix("Format:") {
            caps.wide_int |= f.contains("S32_LE") || f.contains("S24_3LE") || f.contains("S24_LE");
        }
    }
    caps.rates.sort_unstable();
    (!caps.rates.is_empty()).then_some(caps)
}

/// What a write the device didn't take means for the stream.
#[derive(Debug, PartialEq)]
pub(crate) enum WriteFailed {
    /// It ran dry, or the computer slept: set up again, it plays on.
    Recover,
    /// It keeps failing, on a card that is there.
    Stalled,
    /// The card is gone (or, System sound, the sound server).
    Unplugged,
}

/// How often in a row a stream is set up again before it is given up.
const RECOVERIES: u32 = 50;

// Linux' numbers, whatever system the tests run on.
const EINTR: i32 = 4;
/// The stream ran dry.
const EPIPE: i32 = 32;
/// The computer's sleep stopped it.
const ESTRPIPE: i32 = 86;

impl WriteFailed {
    /// `errno`: the write's; `before`: how many failed in a row before it; `there`: whether the
    /// card is plugged in (looked at only when it matters).
    pub(crate) fn of(errno: i32, before: u32, there: impl FnOnce() -> bool) -> Self {
        if ![EPIPE, ESTRPIPE, EINTR].contains(&errno) {
            Self::Unplugged
        } else if before < RECOVERIES {
            Self::Recover
        } else if there() {
            Self::Stalled
        } else {
            // (A DAC pulled out may seem only to run dry, up to the moment its card goes.)
            Self::Unplugged
        }
    }
}

/// A notice on `tx` whenever a sound card's files under `dev` (`/dev`) come, go, or are handed
/// to the listener, for as long as something listens. The thread behind it sleeps until then.
#[cfg(target_os = "linux")]
pub(crate) fn watch(dev: std::path::PathBuf, tx: std::sync::mpsc::Sender<()>) -> io::Result<()> {
    use std::io::Read;
    use std::os::fd::{AsRawFd, FromRawFd};
    use std::os::unix::ffi::OsStrExt;

    // SAFETY: a plain call; the descriptor it answers is ours alone, and `File` closes it.
    let mut inotify = unsafe {
        match libc::inotify_init1(libc::IN_CLOEXEC) {
            -1 => return Err(io::Error::last_os_error()),
            fd => std::fs::File::from_raw_fd(fd),
        }
    };
    let add = |inotify: &std::fs::File, folder: &Path, what: u32| -> io::Result<i32> {
        let path = std::ffi::CString::new(folder.as_os_str().as_bytes())?;
        // SAFETY: a live descriptor, and a path that lasts for the call.
        match unsafe { libc::inotify_add_watch(inotify.as_raw_fd(), path.as_ptr(), what | libc::IN_ONLYDIR) } {
            -1 => Err(io::Error::last_os_error()),
            wd => Ok(wd),
        }
    };
    // The cards' folder; without one, what it is to be made in. (Watched already: the same watch.)
    let cards = move |inotify: &std::fs::File| -> io::Result<Option<i32>> {
        let folder = dev.join(CARDS_FOLDER);
        // (IN_ATTRIB: a new card's files are root's until udev has handed them over, a moment
        // later. Opening or playing makes no notice.)
        let changes = libc::IN_CREATE | libc::IN_DELETE | libc::IN_ATTRIB | libc::IN_DELETE_SELF;
        if let Ok(wd) = add(inotify, &folder, changes) {
            return Ok(Some(wd));
        }
        add(inotify, &dev, libc::IN_CREATE)?;
        // (Made just before that watch began?)
        Ok(add(inotify, &folder, changes).ok())
    };
    // (Once here, so that a failure is told to the caller.)
    cards(&inotify)?;
    std::thread::Builder::new().name("hifi-cards".into()).spawn(move || {
        let mut buf = [0u8; 4096];
        loop {
            let read = cards(&inotify).and_then(|watch| Ok((watch, inotify.read(&mut buf)?)));
            match read {
                Ok((watch, n)) if of_cards(&buf[..n], watch) => {
                    if tx.send(()).is_err() {
                        return;
                    }
                }
                Ok(_) => {}
                Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
                Err(e) => return log::warn!("sound cards coming and going won't be noticed any more: {e}"),
            }
        }
    })?;
    Ok(())
}

/// The folder in `/dev` that holds the cards' files.
const CARDS_FOLDER: &str = "snd";

/// Whether one of the notices in `events` (as `inotify` gives them) is of the sound cards'
/// folder: under its own `watch`, or of the folder itself being made. The rest are other
/// devices', from the time the folder was waited for.
fn of_cards(mut events: &[u8], watch: Option<i32>) -> bool {
    // struct inotify_event: i32 wd, u32 mask, u32 cookie, u32 len, then the name in `len` bytes,
    // filled up with zeros.
    const HEAD: usize = 16;
    let word = |event: &[u8], at: usize| [event[at], event[at + 1], event[at + 2], event[at + 3]];
    while events.len() >= HEAD {
        let wd = i32::from_ne_bytes(word(events, 0));
        let end = HEAD.saturating_add(u32::from_ne_bytes(word(events, 12)) as usize).min(events.len());
        let name = events[HEAD..end].split(|b| *b == 0).next().unwrap_or_default();
        // (-1: more happened than the kernel kept.)
        if wd == -1 || Some(wd) == watch || name == CARDS_FOLDER.as_bytes() {
            return true;
        }
        events = &events[end..];
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A folder of the test's own, empty, gone with it.
    struct Folder(std::path::PathBuf);

    impl Folder {
        fn new(name: &str) -> Self {
            let dir = std::env::temp_dir().join(format!("bitspring-asound-{name}-{}", std::process::id()));
            let _ = std::fs::remove_dir_all(&dir);
            std::fs::create_dir_all(&dir).unwrap();
            Self(dir)
        }

        fn write(&self, file: &str, text: &str) {
            let path = self.0.join(file);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(path, text).unwrap();
        }
    }

    impl Drop for Folder {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    const LAPTOP: &str = "00-00: ALC257 Analog : ALC257 Analog : playback 1 : capture 1\n\
                          00-03: HDMI 0 : HDMI 0 : playback 1\n\
                          00-06: DMIC (*) :  : capture 1\n";

    #[test]
    fn the_outputs_are_the_devices_that_play_on_the_cards_there() {
        let proc = Folder::new("outputs");
        // No sound card at all, and nothing the kernel would list one in.
        assert_eq!(outputs(&proc.0).unwrap(), Vec::<String>::new());

        proc.write("pcm", LAPTOP);
        proc.write("card0/id", "PCH\n");
        assert_eq!(outputs(&proc.0).unwrap(), ["alsa:PCH:0", "alsa:PCH:3"]);

        // A DAC is plugged in, then one whose card went between the two reads.
        proc.write("pcm", &format!("{LAPTOP}01-00: USB Audio : USB Audio : playback 1\n02-00: USB Audio : USB Audio : playback 1\n"));
        proc.write("card1/id", "Q7\n");
        assert_eq!(outputs(&proc.0).unwrap(), ["alsa:PCH:0", "alsa:PCH:3", "alsa:Q7:0"]);
    }

    #[test]
    fn a_card_is_there_while_the_kernel_has_a_folder_under_its_id() {
        let proc = Folder::new("there");
        assert!(card_there(&proc.0, "Q7"), "no list: nothing to go by");
        proc.write("cards", " 0 [PCH            ]: HDA-Intel - HDA Intel PCH\n");
        assert!(!card_there(&proc.0, "Q7"));
        std::fs::create_dir(proc.0.join("Q7")).unwrap();
        assert!(card_there(&proc.0, "Q7"));
    }

    /// The kernel's own layout (sound/usb/proc.c), playing, with a microphone beside it.
    #[test]
    fn a_usb_cards_rates_are_read_without_opening_it() {
        const RATES: [u32; 5] = [44_100, 48_000, 96_000, 384_000, 768_000];
        let list = "FiiO Q7 at usb-0000:00:14.0-2, high speed : USB Audio\n\
                    \n\
                    Playback:\n\
                    \x20 Status: Running\n\
                    \x20   Interface = 1\n\
                    \x20   Altset = 1\n\
                    \x20 Interface 1\n\
                    \x20   Altset 1\n\
                    \x20   Format: S32_LE\n\
                    \x20   Channels: 2\n\
                    \x20   Endpoint: 0x01 (1 OUT) (ASYNC)\n\
                    \x20   Rates: 384000, 44100, 48000, 96000, 11025\n\
                    \x20 Interface 1\n\
                    \x20   Altset 2\n\
                    \x20   Format: SPECIAL DSD_U32_BE\n\
                    \x20   Channels: 2\n\
                    \x20   Rates: 44100, 48000, 96000, 384000\n\
                    \n\
                    Capture:\n\
                    \x20 Interface 2\n\
                    \x20   Altset 1\n\
                    \x20   Format: S16_LE\n\
                    \x20   Channels: 8\n\
                    \x20   Rates: 768000\n";
        assert_eq!(usb_caps(list, &RATES), Some(Caps { rates: vec![44_100, 48_000, 96_000, 384_000], max_channels: 2, wide_int: true }));
        // Any rate between two: which of ours it takes is found by asking the card.
        assert_eq!(usb_caps("Playback:\n  Format: S16_LE\n  Channels: 2\n  Rates: 8000 - 96000 (continuous)\n", &RATES), None);
        assert_eq!(usb_caps("Playback:\n  Format: S16_LE\n  Channels: 1\n  Rates: 48000\n", &RATES), Some(Caps { rates: vec![48_000], max_channels: 2, wide_int: false }));
    }

    #[test]
    fn a_dac_pulled_out_while_it_plays_is_unplugged_and_not_stalled() {
        let unasked = || -> bool { unreachable!("the card isn't looked at for this") };
        // The kernel's answers once the card is gone: ENODEV, EBADFD, EIO.
        for errno in [19, 77, 5] {
            assert_eq!(WriteFailed::of(errno, 0, unasked), WriteFailed::Unplugged);
        }
        // Ran dry, or slept: it goes on, but not for ever.
        for errno in [EPIPE, ESTRPIPE, EINTR] {
            assert_eq!(WriteFailed::of(errno, 0, unasked), WriteFailed::Recover);
            assert_eq!(WriteFailed::of(errno, RECOVERIES - 1, unasked), WriteFailed::Recover);
            assert_eq!(WriteFailed::of(errno, RECOVERIES, || true), WriteFailed::Stalled);
            assert_eq!(WriteFailed::of(errno, RECOVERIES, || false), WriteFailed::Unplugged);
        }
    }

    /// One notice as the kernel lays it out: the name filled up to a multiple of 16.
    fn event(wd: i32, name: &str) -> Vec<u8> {
        let len = if name.is_empty() { 0 } else { (name.len() + 1).next_multiple_of(16) };
        let mut e = Vec::new();
        e.extend(wd.to_ne_bytes());
        e.extend(0x100u32.to_ne_bytes());
        e.extend(0u32.to_ne_bytes());
        e.extend((len as u32).to_ne_bytes());
        e.extend(name.as_bytes());
        e.resize(16 + len, 0);
        e
    }

    #[test]
    fn only_what_happens_to_sound_cards_is_a_notice() {
        assert!(of_cards(&event(1, "controlC1"), Some(1)));
        // The folder itself (its access changed): no name.
        assert!(of_cards(&event(1, ""), Some(1)));
        // Other devices, from the time the folder was waited for in /dev (watch 1).
        let others = [event(1, "hidraw3"), event(1, "sndstat")].concat();
        assert!(!of_cards(&others, Some(2)));
        assert!(!of_cards(&others, None));
        assert!(of_cards(&[others.clone(), event(2, "pcmC1D0p")].concat(), Some(2)));
        assert!(of_cards(&[others, event(1, "snd")].concat(), None));
        // Too much at once for the kernel to keep: anything may have happened.
        assert!(of_cards(&event(-1, ""), Some(2)));
        // Cut short: no panic.
        assert!(!of_cards(&event(1, "hidraw3")[..20], Some(2)));
        assert!(!of_cards(&[], Some(2)));
    }

    /// The kernel's real notices, on a folder standing in for /dev.
    #[cfg(target_os = "linux")]
    #[test]
    fn a_card_that_comes_or_goes_is_noticed() {
        use std::sync::mpsc::{self, Receiver};
        use std::time::Duration;

        /// A notice came; those of the same change are taken with it.
        fn noticed(rx: &Receiver<()>) -> bool {
            let first = rx.recv_timeout(Duration::from_secs(5)).is_ok();
            while rx.recv_timeout(Duration::from_millis(200)).is_ok() {}
            first
        }
        let quiet = |rx: &Receiver<()>| rx.recv_timeout(Duration::from_millis(300)).is_err();

        // No sound card yet, and no folder for one.
        let dev = Folder::new("dev");
        let (tx, rx) = mpsc::channel();
        watch(dev.0.clone(), tx).unwrap();
        dev.write("hidraw0", "");
        assert!(quiet(&rx), "not a sound card");
        std::fs::create_dir(dev.0.join("snd")).unwrap();
        assert!(noticed(&rx), "the folder is made");
        dev.write("snd/controlC1", "");
        assert!(noticed(&rx), "a card comes");
        assert!(std::fs::read(dev.0.join("snd/controlC1")).is_ok() && quiet(&rx), "opening it is no change");
        let handed = std::os::unix::fs::PermissionsExt::from_mode(0o660);
        std::fs::set_permissions(dev.0.join("snd/controlC1"), handed).unwrap();
        assert!(noticed(&rx), "udev hands it over");
        std::fs::remove_file(dev.0.join("snd/controlC1")).unwrap();
        assert!(noticed(&rx), "it goes");
        dev.write("hidraw1", "");
        assert!(quiet(&rx), "still not a sound card");
        // The last card takes the folder with it, and the next brings it back.
        std::fs::remove_dir(dev.0.join("snd")).unwrap();
        assert!(noticed(&rx));
        dev.write("snd/controlC1", "");
        assert!(noticed(&rx));
    }
}
