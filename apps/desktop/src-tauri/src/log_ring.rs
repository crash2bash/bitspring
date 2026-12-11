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

/// `text` for the ring with anything that could name what the user listens to taken out,
/// whichever module logged it: an error passed up from below (a stream, a file) can carry a
/// media server's URL or a file's path, with the artist, album and file name in it. A URL
/// ("scheme://…", up to a space, a double quote or the end of its clause: ": ", "; ", ", ")
/// becomes "<url>", brackets in it included ("[fd00::1]"); an absolute path, "<path>", up to
/// the end of its clause too but not a space, as a file name can have spaces (a URL's are
/// escaped), nor a quote or bracket other than the one it was opened by ("Guns N' Roses"). The system's own paths stay (/dev, /proc, /sys: a USB device's node).
pub fn scrub(text: &str) -> String {
    const SYSTEM: [&str; 3] = ["/dev/", "/proc/", "/sys/"];
    let b = text.as_bytes();
    let stop = |c: u8| c.is_ascii_whitespace() || matches!(c, b'"' | b'\'' | b'<' | b'>' | b'(' | b')' | b'[' | b']' | b'`');
    // ": " or "; " (", " too, `comma`): where an error's clause ends.
    let clause_end = |e: usize, comma: bool| {
        (matches!(b[e], b':' | b';') || (comma && b[e] == b',')) && b.get(e + 1).is_none_or(|c| c.is_ascii_whitespace())
    };
    let mut out = String::with_capacity(text.len());
    // `done`: what is copied or replaced; `j`: where the scan is. Both only ever stop at ASCII
    // bytes or the end, so every slice falls on a char boundary.
    let (mut done, mut j) = (0, 0);
    while j < b.len() {
        if b[j..].starts_with(b"://") {
            let mut s = j;
            while s > done && (b[s - 1].is_ascii_alphanumeric() || matches!(b[s - 1], b'+' | b'.' | b'-')) {
                s -= 1;
            }
            if s < j && b[s].is_ascii_alphabetic() {
                let mut e = j + 3;
                while e < b.len() && !b[e].is_ascii_whitespace() && !matches!(b[e], b'"' | b'<' | b'>' | b'`') && !clause_end(e, true) {
                    e += 1;
                }
                out.push_str(&text[done..s]);
                out.push_str("<url>");
                (done, j) = (e, e);
                continue;
            }
        }
        let starts = j == 0 || stop(b[j - 1]) || b[j - 1] == b'=';
        if b[j] == b'/' && starts && b.get(j + 1).is_some_and(|&c| c.is_ascii_alphanumeric() || matches!(c, b'_' | b'.' | b'~') || c >= 0x80) {
            let mut e = j + 1;
            while e < b.len() && !matches!(b[e], b'"' | b'\n' | b'\r' | b'\t') && !clause_end(e, false) {
                e += 1;
            }
            // In quotes, the path ends at the last one ("'/a/Guns N' Roses/b' failed"); a bracket
            // after it that none in it opened isn't its own ("(at /a/b (Live).flac)").
            match j.checked_sub(1).map(|i| b[i]) {
                Some(q @ (b'\'' | b'`')) => {
                    if let Some(k) = b[j + 1..e].iter().rposition(|&c| c == q) {
                        e = j + 1 + k;
                    }
                }
                _ => {
                    for (open, close) in [(b'(', b')'), (b'[', b']')] {
                        let opened = b[j..e].iter().filter(|&&c| c == open).count();
                        let mut closed = b[j..e].iter().filter(|&&c| c == close).count();
                        while closed > opened && e > j + 1 && b[e - 1] == close {
                            e -= 1;
                            closed -= 1;
                        }
                    }
                }
            }
            // (One segment, "/storage", names nothing; and the system's own stay.)
            if b[j + 1..e].contains(&b'/') && !SYSTEM.iter().any(|p| text[j..].starts_with(p)) {
                out.push_str(&text[done..j]);
                out.push_str("<path>");
                (done, j) = (e, e);
                continue;
            }
        }
        j += 1;
    }
    out.push_str(&text[done..]);
    out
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
    fn urls_and_paths_are_taken_out() {
        for (raw, shared) in [
            (
                "decode: demux: refused a redirect off the local network: https://example.invalid/albums/Artist/Track.wav?k=1",
                "decode: demux: refused a redirect off the local network: <url>",
            ),
            (
                "network source: http://192.168.1.5:9000/disk/Some%20Artist/a.flac; reconnecting at byte 5",
                "network source: <url>; reconnecting at byte 5",
            ),
            ("renderer http://192.168.1.5:49152/desc.xml answered 500", "renderer <url> answered 500"),
            ("from http://[fd00::1]:9000/music/(Live)/track.flac?token=abc ended", "from <url> ended"),
            ("open /storage/Music/Guns N' Roses/Patience (Live) [2018].flac: failed", "open <path>: failed"),
            ("tried '/storage/Music/a b/c.flac' and gave up", "tried '<path>' and gave up"),
            ("(/sdcard/Music/x (y)/z.flac)", "(<path>)"),
            ("[at /sdcard/Music/a [2018]/b.flac]", "[at <path>]"),
            ("open /storage/emulated/0/Music/Some Artist/01 Track.flac: No such file", "open <path>: No such file"),
            ("open /storage/emulated/0/Music/a.flac", "open <path>"),
            ("(at /sdcard/Музыка/Альбом/трек.flac)", "(at <path>)"),
            ("can't seek this file, decoding from the start: \"/mnt/media/x/y.dsf\" ended", "can't seek this file, decoding from the start: \"<path>\" ended"),
            ("picked content://com.android.externalstorage.documents/tree/primary%3AMusic", "picked <url>"),
            ("file=/data/user/0/app/files/x.wav;", "file=<path>;"),
        ] {
            assert_eq!(scrub(raw), shared, "{raw}");
        }
        for kept in [
            "USB direct: closing device /dev/bus/usb/001/005: busy",
            "Native rate: 44.1/48 kHz, on/off, I/O error",
            "USB direct: FiiO Q7 (android:Usb:FiiO Q7) at 96000 Hz",
            "the root / and /storage alone",
            "",
            "ünïcödé / тест",
        ] {
            assert_eq!(scrub(kept), kept);
        }
    }

    #[test]
    fn clock_is_the_utc_time_of_day() {
        // 2026-12-06 13:05:09.042 UTC
        let d = Duration::from_millis(1_796_562_309_042);
        assert_eq!(clock(d), "13:05:09.042");
        assert_eq!(clock(Duration::ZERO), "00:00:00.000");
    }
}
