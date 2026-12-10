//! The last lines the Android logger sent to logcat, kept in memory: a tester without adb can
//! send them to us from the output sheet ("Output log", command `output_log`). Plain code with
//! no JNI, so the tests run on any computer; `android_media.rs` fills it and reads it.

use std::collections::VecDeque;
use std::time::Duration;

/// Lines oldest first, at most `max_lines` of them and `max_bytes` of text: a new line pushes
/// the oldest out. A push is a move into the queue (the line is made before the lock is taken),
/// so the threads that log near the audio hold the lock only briefly.
pub struct LogRing {
    lines: VecDeque<String>,
    bytes: usize,
    max_lines: usize,
    max_bytes: usize,
}

/// One message longer than this is cut: a dump of a long list mustn't push out everything else.
const MAX_LINE: usize = 4096;

impl LogRing {
    pub const fn new(max_lines: usize, max_bytes: usize) -> Self {
        LogRing { lines: VecDeque::new(), bytes: 0, max_lines, max_bytes }
    }

    pub fn push(&mut self, mut line: String) {
        if line.len() > MAX_LINE {
            let mut end = MAX_LINE;
            while !line.is_char_boundary(end) {
                end -= 1;
            }
            line.truncate(end);
            line.push('…');
            // (Or the huge message's whole allocation stays in the ring.)
            line.shrink_to_fit();
        }
        self.bytes += line.len();
        self.lines.push_back(line);
        while self.lines.len() > self.max_lines || (self.bytes > self.max_bytes && self.lines.len() > 1) {
            let Some(old) = self.lines.pop_front() else { break };
            self.bytes -= old.len();
        }
    }

    /// The lines, oldest first, one per text line.
    pub fn text(&self) -> String {
        let mut out = String::with_capacity(self.bytes + self.lines.len());
        for l in &self.lines {
            out.push_str(l);
            out.push('\n');
        }
        out
    }

    pub fn len(&self) -> usize {
        self.lines.len()
    }
}

/// The engine's modules whose messages name what the user listens to (titles, paths, playlist
/// and library ids, lyrics, marks), the app's own files (`store`) or the accounts it keeps
/// passwords for (`secrets`: an SMB server's name among them): never in the ring.
const PRIVATE_MODULES: [&str; 8] = ["library", "tags", "lyrics", "playlist", "smart", "marks", "store", "secrets"];

/// Whether a `log` record from `target` goes into the ring a tester sends us: the engine's
/// output diagnostics only (android_out, usb_audio, output, decode, dsp, player…), not the
/// modules in [`PRIVATE_MODULES`], nothing of streaming or the app (logcat still has it all).
/// So a module that is let in names no file the user plays in what it logs (see `dts`).
pub fn shareable(target: &str) -> bool {
    let Some(rest) = target.strip_prefix("hifi_engine::") else { return false };
    let module = rest.split("::").next().unwrap_or_default();
    !PRIVATE_MODULES.contains(&module)
}

/// The time of day of `since_epoch` (wall clock, UTC) as "HH:MM:SS.mmm".
pub fn clock(since_epoch: Duration) -> String {
    let ms = since_epoch.as_millis();
    let s = (ms / 1000) % 86_400;
    format!("{:02}:{:02}:{:02}.{:03}", s / 3600, s / 60 % 60, s % 60, ms % 1000)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keeps_the_newest_lines_oldest_first() {
        let mut r = LogRing::new(3, 1000);
        for i in 0..5 {
            r.push(format!("line {i}"));
        }
        assert_eq!(r.text(), "line 2\nline 3\nline 4\n");
        assert_eq!(r.len(), 3);
    }

    #[test]
    fn drops_the_oldest_past_the_byte_cap() {
        let mut r = LogRing::new(100, 25);
        for i in 0..5 {
            r.push(format!("{i}{}", "x".repeat(9)));
        }
        // 10 bytes each: two fit in 25.
        assert_eq!(r.text(), format!("3{x}\n4{x}\n", x = "x".repeat(9)));
        assert!(r.bytes <= 25);
    }

    #[test]
    fn one_line_over_the_byte_cap_stays_alone() {
        let mut r = LogRing::new(100, 25);
        r.push("short".into());
        r.push("y".repeat(40));
        assert_eq!(r.len(), 1);
        assert_eq!(r.text(), format!("{}\n", "y".repeat(40)));
    }

    #[test]
    fn cuts_a_huge_line_at_a_char_boundary() {
        let mut r = LogRing::new(10, 1 << 20);
        r.push("я".repeat(3000)); // 6000 bytes
        let t = r.text();
        assert!(t.len() < MAX_LINE + 8);
        assert!(t.ends_with("…\n"));
        // The cut line doesn't keep the huge message's allocation.
        r.push("z".repeat(1 << 20));
        assert!(r.lines.back().unwrap().capacity() < 2 * MAX_LINE);
    }

    #[test]
    fn only_the_engines_output_diagnostics_are_shared() {
        for t in [
            "hifi_engine::android_out",
            "hifi_engine::usb_audio::stream",
            "hifi_engine::usb_audio::volume",
            "hifi_engine::output",
            "hifi_engine::decode",
            "hifi_engine::dsp",
            "hifi_engine::player",
            "hifi_engine::native_rate",
        ] {
            assert!(shareable(t), "{t}");
        }
        for t in [
            "hifi_engine::library",
            "hifi_engine::library::scan",
            "hifi_engine::tags",
            "hifi_engine::lyrics",
            "hifi_engine::playlist",
            "hifi_engine::smart",
            "hifi_engine::marks",
            "hifi_engine::store",
            "hifi_engine::secrets",
            "hifi_engine",
            "hifi_streaming::qobuz",
            "hifi_desktop",
            "hifi_desktop::android_media",
            "hifi_desktop_lib::native",
            "bitspring_native::android_media",
            "symphonia_core::probe",
            "",
        ] {
            assert!(!shareable(t), "{t}");
        }
        // A module that only starts like a private one is still the engine's own.
        assert!(shareable("hifi_engine::tagsoup"));
    }

    #[test]
    fn clock_is_the_utc_time_of_day() {
        // 2026-12-06 13:05:09.042 UTC
        let d = Duration::from_millis(1_796_562_309_042);
        assert_eq!(clock(d), "13:05:09.042");
        assert_eq!(clock(Duration::ZERO), "00:00:00.000");
    }
}
