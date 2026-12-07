//! DTS audio: `.dts` files, and DTS-CD — a DTS stream hidden in the samples of ordinary 16-bit
//! stereo PCM (a CD, and the FLAC, WAV, APE… ripped from it), which plays as loud noise
//! unless it is decoded.
//!
//! Both are decoded (by [`crate::dts_core`]) to PCM with the speakers the stream has, and play
//! through the multichannel path like any 5.1 file: channel for channel on a 5.1 device,
//! folded down to stereo on a DAC with two channels. Never bit-perfect: what plays is a
//! decoder's output, so a DTS track counts as lossy (no bit depth, headroom for its overs).
//!
//! A DTS-CD is told from music by its frames ([`dts_core::Sniffer`]), never by the file's
//! name, and only 16-bit stereo PCM at 44.1 or 48 kHz is looked at. Its PCM is decoded as
//! usual, by the file's own decoder, and turned into the DTS stream's PCM on the way into the
//! track ([`Cd`]), sample for sample: each frame plays where it lies in the PCM, so the
//! length, seeking and CUE sheets are the PCM's. (Where one file of an album ends and the next
//! begins, the frame cut in two is lost: a few milliseconds of silence, as with any player.)

use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;
use std::sync::Arc;

use anyhow::{Context, Result, anyhow, bail};

use crate::decode::{Track, TrackMeta, WINDOW_BYTES};
use crate::dts_core::{self, Header, Packing, Sniffer, Stream, Verdict};

/// How the library names a DTS-CD (whatever file it's in) and a `.dts` file.
pub const CD_FORMAT: &str = "DTS-CD";
pub const FILE_FORMAT: &str = "DTS";

/// Frames decoded ahead of a seek point and dropped: the filter banks and predictors are
/// settled by the time the wanted sample comes.
const PRE_ROLL_FRAMES: usize = 2;

pub fn is_dts_path(p: &Path) -> bool {
    p.extension().and_then(|e| e.to_str()).is_some_and(|e| e.eq_ignore_ascii_case("dts"))
}

/// What a DTS stream decodes to: its sample rate, and its channels in the track's order.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Found {
    pub packing: Packing,
    pub header: Header,
}

impl Found {
    pub fn channels(&self) -> usize {
        self.header.channels()
    }

    /// Give `track` (as opened for the PCM the stream hides in, or made for a `.dts` file) the
    /// shape of what the stream decodes to.
    fn shape(&self, track: &mut Track) {
        track.channels = self.channels();
        track.layout = self.header.layout();
        track.bits_per_sample = None;
        track.float = false;
        track.lossy = true;
    }
}

// ---------------------------------------------------------------------------------------------
// DTS-CD
// ---------------------------------------------------------------------------------------------

/// PCM that could carry DTS: 16-bit stereo at 44.1 or 48 kHz, losslessly stored.
pub(crate) fn may_hide_dts(rate: u32, channels: usize, bits: Option<u32>, lossy: bool) -> bool {
    !lossy && channels == 2 && bits == Some(16) && matches!(rate, 44_100 | 48_000)
}

/// The DTS stream a file's PCM is (DTS-CD), when it is one: by the frames at its start,
/// decoded by the file's own decoder. `rate`: the PCM's sample rate, which the stream must
/// have too.
pub(crate) fn sniff_file(path: &Path, rate: u32) -> Option<Found> {
    let mut s = Sniffer::new();
    let mut verdict = Verdict::Undecided;
    let mut feed = |pcm: &[i16]| {
        verdict = s.feed(pcm);
        verdict == Verdict::Undecided
    };
    let read = if crate::lossless::is_lossless_extra(path) { crate::lossless::pcm16(path, &mut feed) } else { crate::decode::pcm16(path, &mut feed) };
    if let Err(e) = read {
        log::debug!("{}: no PCM to look for DTS in: {e:#}", path.display());
        return None;
    }
    if verdict == Verdict::Undecided {
        verdict = s.end();
    }
    match verdict {
        Verdict::Dts(packing, header) if header.sample_rate == rate => Some(Found { packing, header }),
        _ => None,
    }
}

/// A file's PCM as the DTS stream it hides, for a track opened on it: what it decodes to,
/// when it does.
pub(crate) fn sniff_track(path: &Path, track: &Track) -> Option<Found> {
    if !may_hide_dts(track.sample_rate, track.channels, track.bits_per_sample, track.lossy) || track.float {
        return None;
    }
    let found = sniff_file(path, track.sample_rate)?;
    log::info!("{}: DTS in PCM ({:?}, {} ch at {} Hz)", path.display(), found.packing, found.channels(), found.header.sample_rate);
    Some(found)
}

/// The PCM of a DTS-CD turned into what its DTS stream decodes to, on the way into the track:
/// 16-bit stereo in, the stream's channels out, one frame out for every frame in (a little
/// later: a DTS frame decodes once all of it is in).
pub(crate) struct Cd {
    stream: Stream,
    found: Found,
    bytes: Vec<u8>,
    /// Stereo frames fed so far.
    fed: u64,
    out: Vec<f32>,
}

impl Cd {
    pub(crate) fn new(found: Found, track: &mut Track) -> Self {
        found.shape(track);
        // Four bytes (two 16-bit samples) per frame of PCM.
        Self { stream: Stream::new(found.packing, found.channels(), 0, 1, 4), found, bytes: Vec::new(), fed: 0, out: Vec::new() }
    }

    /// PCM frames to decode before a seek point (a couple of DTS frames).
    pub(crate) fn pre_roll(&self) -> usize {
        PRE_ROLL_FRAMES * self.found.header.samples()
    }

    fn feed(&mut self, words: impl Iterator<Item = i16>) -> &[f32] {
        self.bytes.clear();
        self.bytes.extend(words.flat_map(i16::to_le_bytes));
        self.fed += self.bytes.len() as u64 / 4;
        self.out.clear();
        self.stream.feed(&self.bytes, &mut self.out);
        &self.out
    }

    /// Interleaved stereo PCM as decoded floats (16-bit samples, so exactly n / 32768).
    pub(crate) fn feed_f32(&mut self, pcm: &[f32]) -> &[f32] {
        self.feed(pcm.iter().map(|&s| (s * 32768.0).round().clamp(-32768.0, 32767.0) as i16))
    }

    /// Interleaved stereo PCM as 16-bit integers.
    pub(crate) fn feed_i32(&mut self, pcm: &[i32]) -> &[f32] {
        self.feed(pcm.iter().map(|&s| s.clamp(-32768, 32767) as i16))
    }

    /// Whether more is ready without more PCM: take it with [`drain`](Self::drain) until not.
    pub(crate) fn pending(&self) -> bool {
        self.stream.pending()
    }

    /// The next part of what is [`pending`](Self::pending).
    pub(crate) fn drain(&mut self) -> &[f32] {
        self.out.clear();
        self.stream.feed(&[], &mut self.out);
        &self.out
    }

    /// The PCM ended: the rest, up to as many frames as went in (the first part; the others
    /// while [`pending`](Self::pending)).
    pub(crate) fn finish(&mut self) -> &[f32] {
        self.out.clear();
        self.stream.finish(self.fed, &mut self.out);
        &self.out
    }
}

// ---------------------------------------------------------------------------------------------
// .dts files
// ---------------------------------------------------------------------------------------------

/// A `.dts` file, from its first frames.
#[derive(Debug, Clone)]
pub struct Info {
    pub found: Found,
    /// Where its first frame is, and the bytes every frame takes.
    first: u64,
    frame_bytes: u64,
    /// Samples per channel.
    pub frames: u64,
}

impl Info {
    pub fn sample_rate(&self) -> u32 {
        self.found.header.sample_rate
    }

    pub fn duration_secs(&self) -> f64 {
        self.frames as f64 / self.sample_rate() as f64
    }

    /// Where the frame that holds `sample` starts, and its first sample.
    fn frame_of(&self, sample: u64) -> (u64, u64) {
        let per = self.found.header.samples() as u64;
        let k = sample / per;
        (self.first + k * self.frame_bytes, k * per)
    }
}

/// Bytes of a `.dts` file looked at for its first frame (past any junk or tag in front).
const PROBE_BYTES: u64 = 1 << 20;

pub fn probe(path: &Path) -> Result<Info> {
    let mut f = File::open(path).with_context(|| format!("open {}", path.display()))?;
    let len = f.metadata()?.len();
    let mut head = Vec::new();
    (&mut f).take(PROBE_BYTES + 2 * dts_core::MAX_FRAME_BYTES as u64).read_to_end(&mut head)?;
    // The first frame that the next one follows straight on (or the last of a short file).
    let mut framer = dts_core::Framer::at(0, None);
    framer.push(&head);
    let mut first: Option<(u64, u64, Packing, Header)> = None;
    while let Some(fr) = framer.next_frame() {
        let this = (fr.offset, fr.packed_len as u64, fr.packing, fr.header);
        match first {
            Some((at, n, p, h)) if at + n == fr.offset && p == fr.packing && h.channels() == fr.header.channels() => break,
            _ if fr.offset > PROBE_BYTES => {
                first = None;
                break;
            }
            _ => first = Some(this),
        }
    }
    let (first, frame_bytes, packing, header) = first.ok_or_else(|| anyhow!("no DTS audio found"))?;
    let frames = (len - first) / frame_bytes * header.samples() as u64;
    Ok(Info { found: Found { packing, header }, first, frame_bytes, frames })
}

/// The file's length from its header alone.
pub(crate) fn header_duration(path: &Path) -> Option<f64> {
    probe(path).ok().map(|i| i.duration_secs())
}

/// Open a `.dts` file for playback from `start_secs`; decoding runs on in the background.
pub fn open_at(path: &Path, start_secs: f64) -> Result<Arc<Track>> {
    open_range_at(path, None, start_secs, TrackMeta::default())
}

/// [`open_at`] for one track of an image (a CUE sheet's): `start_secs` counts from the start
/// of that part, decoding stops at its end, and the sheet's tags (`meta`) win.
pub fn open_range_at(path: &Path, range: Option<crate::cue::Range>, start_secs: f64, mut meta: TrackMeta) -> Result<Arc<Track>> {
    let info = probe(path)?;
    let rate = info.sample_rate();
    if rate > crate::decode::MAX_PCM_RATE {
        bail!("DTS: implausible sample rate {rate} Hz");
    }
    let first = range.map_or(0, |r| r.start_at(rate) as u64).min(info.frames);
    let end = range.and_then(|r| r.len_at(rate)).map_or(info.frames, |len| (first + len as u64).min(info.frames));
    let length = end - first;
    let start = ((start_secs.max(0.0) * rate as f64) as u64).min(length);
    let from = (first + start).saturating_sub(PRE_ROLL_FRAMES as u64 * info.found.header.samples() as u64);
    let (offset, sample) = info.frame_of(from);
    let mut skip = (first + start - sample) as usize;
    let mut left = (length - start) as usize;
    if meta.cover.is_none() {
        meta.cover = crate::decode::folder_cover(path);
    }
    let mut track = Track::new(rate, info.found.channels(), None, true, meta, length as usize);
    info.found.shape(&mut track);
    let track = Arc::new(track.starting_at(start as usize).windowed(WINDOW_BYTES));
    let mine = track.clone();
    let mut file = File::open(path).with_context(|| format!("open {}", path.display()))?;
    file.seek(SeekFrom::Start(offset))?;
    let h = info.found.header;
    let mut stream = Stream::new(info.found.packing, h.channels(), info.first, h.samples() as u64, info.frame_bytes).starting(offset, sample);
    let ch = h.channels();
    std::thread::Builder::new().name("hifi-dts".into()).spawn(move || {
        let _guard = crate::decode::FinishOnPanic(&mine);
        let mut buf = vec![0u8; 1 << 16];
        let mut pcm: Vec<f32> = Vec::new();
        let result = (|| -> Result<()> {
            let (mut at_end, mut finished) = (false, false);
            while left > 0 {
                if !mine.make_room(|| Arc::strong_count(&mine) > 1) {
                    return Ok(());
                }
                pcm.clear();
                if stream.pending() {
                    stream.feed(&[], &mut pcm);
                } else if at_end {
                    if finished {
                        break;
                    }
                    finished = true;
                    stream.finish(end, &mut pcm);
                } else {
                    let n = file.read(&mut buf)?;
                    if n == 0 {
                        at_end = true;
                        continue;
                    }
                    stream.feed(&buf[..n], &mut pcm);
                }
                let frames = pcm.len() / ch;
                let s = skip.min(frames);
                skip -= s;
                let n = (frames - s).min(left);
                left -= n;
                if n > 0 && !mine.push(&pcm[s * ch..(s + n) * ch]) {
                    return Ok(());
                }
            }
            Ok(())
        })();
        mine.finish(result.err().map(|e| format!("{e:#}")));
    })?;
    Ok(track)
}

#[cfg(test)]
mod tests {
    use std::path::PathBuf;
    use std::time::Duration;

    use super::*;
    use crate::channels::Speaker::*;
    use crate::cue::{Range, track_path};
    use crate::dsd::DsdMode;
    use crate::dts_core::tests::{self as synth, CD, Shape};
    use crate::library::scan_file;

    fn tmp(name: &str) -> PathBuf {
        std::env::temp_dir().join(format!("bitspring-dts-test-{}-{name}", std::process::id()))
    }

    /// A 16-bit stereo WAV of `pcm` (interleaved) at `rate`.
    fn write_wav(path: &Path, rate: u32, pcm: &[i16]) {
        let data: Vec<u8> = pcm.iter().flat_map(|s| s.to_le_bytes()).collect();
        let mut w = Vec::new();
        w.extend_from_slice(b"RIFF");
        w.extend_from_slice(&(36 + data.len() as u32).to_le_bytes());
        w.extend_from_slice(b"WAVEfmt ");
        w.extend_from_slice(&16u32.to_le_bytes());
        w.extend_from_slice(&1u16.to_le_bytes());
        w.extend_from_slice(&2u16.to_le_bytes());
        w.extend_from_slice(&rate.to_le_bytes());
        w.extend_from_slice(&(rate * 4).to_le_bytes());
        w.extend_from_slice(&4u16.to_le_bytes());
        w.extend_from_slice(&16u16.to_le_bytes());
        w.extend_from_slice(b"data");
        w.extend_from_slice(&(data.len() as u32).to_le_bytes());
        w.extend_from_slice(&data);
        std::fs::write(path, w).unwrap();
    }

    /// The same as a 16-bit stereo FLAC.
    fn write_flac(path: &Path, rate: u32, pcm: &[i16]) {
        use crate::net::encode::{Codec, Encoder, Format};
        let mut enc = Encoder::new(Format { codec: Codec::Flac, rate, channels: 2, bits: 16 });
        let mut bytes = enc.header();
        let samples: Vec<i32> = pcm.iter().map(|&s| s as i32).collect();
        for block in samples.chunks(4096 * 2) {
            enc.encode(block, &mut bytes);
        }
        std::fs::write(path, bytes).unwrap();
    }

    /// Everything `track` decodes to, once it has.
    fn all(track: &Track) -> Vec<f32> {
        let mut v = Vec::new();
        crate::quality::read_all(track, |s| v.extend_from_slice(s)).unwrap();
        v
    }

    /// The samples of `track` from frame `from` on, against `want` (frames of `ch` channels
    /// from 0).
    fn plays_from(track: &Track, from: usize, want: &[f32]) {
        let ch = track.channels;
        assert!(track.wait_for(usize::MAX, Duration::from_secs(30)));
        assert_eq!(track.held_from(), from);
        assert_eq!(track.frames() * ch, want.len());
        let worst = (from..track.frames()).flat_map(|f| (0..ch).map(move |c| (f, c))).map(|(f, c)| (track.sample(f, c) - want[f * ch + c]).abs()).fold(0f32, f32::max);
        assert!(worst < 1e-6, "off by {worst} from frame {from}");
    }


    #[test]
    fn a_dts_cd_lists_and_plays_as_5_1() {
        let (lead, frames) = (141, 100);
        let pcm = synth::cd_pcm(lead, frames);
        let mut want = vec![0.0; lead * 6];
        want.extend(synth::decoded(CD, frames));
        for (name, write) in [("cd.wav", write_wav as fn(&Path, u32, &[i16])), ("cd.flac", write_flac)] {
            let path = tmp(name);
            write(&path, 44_100, &pcm);
            let (info, _) = scan_file(&path).unwrap();
            assert_eq!((info.format.as_str(), info.channels, info.sample_rate, info.bits, info.lossless), (CD_FORMAT, 6, 44_100, None, false), "{name}");
            // (The PCM's length: the test's FLAC encoder streams, so its header has none.)
            if name.ends_with(".wav") {
                assert!((info.duration - (pcm.len() / 2) as f64 / 44_100.0).abs() < 1e-3, "{}", info.duration);
            }

            let t = crate::open_file(&path, DsdMode::Pcm).unwrap();
            assert_eq!((t.channels, t.bits_per_sample, t.lossy), (6, None, true));
            assert_eq!(t.layout, vec![FrontLeft, FrontRight, FrontCenter, Lfe, SideLeft, SideRight]);
            assert_eq!(crate::channels::name(&t.layout), "5.1");
            assert_eq!(all(&t), want, "{name}");

            // Opened in the middle (a seek): the same samples from there on.
            let t = crate::open_file_at(&path, DsdMode::Pcm, 1.0).unwrap();
            plays_from(&t, 44_100, &want);

            // A CUE sheet's track of it: seconds 1 to 2.
            let range = Range { start: 75, end: Some(150) };
            let t = crate::open_file(Path::new(&track_path(path.to_str().unwrap(), range)), DsdMode::Pcm).unwrap();
            assert_eq!(t.channels, 6);
            assert_eq!(all(&t), want[44_100 * 6..88_200 * 6], "{name}");
            let _ = std::fs::remove_file(&path);
        }
    }

    #[test]
    fn music_stays_stereo() {
        let rate = 44_100.0;
        let pcm: Vec<i16> = (0..44_100 * 3)
            .flat_map(|i| {
                let t = i as f64 / rate;
                let s = (2.0 * std::f64::consts::PI * 440.0 * t).sin() * 0.5;
                [(s * 32_767.0) as i16, (-s * 30_000.0) as i16]
            })
            .collect();
        for (name, write) in [("music.wav", write_wav as fn(&Path, u32, &[i16])), ("music.flac", write_flac)] {
            let path = tmp(name);
            write(&path, 44_100, &pcm);
            let (info, _) = scan_file(&path).unwrap();
            assert_eq!((info.channels, info.bits, info.lossless), (2, Some(16), true), "{name}");
            assert_ne!(info.format, CD_FORMAT);
            let t = crate::open_file(&path, DsdMode::Pcm).unwrap();
            assert_eq!((t.channels, t.bits_per_sample, t.lossy), (2, Some(16), false));
            assert_eq!(all(&t).len(), pcm.len());
            let _ = std::fs::remove_file(&path);
        }
    }

    #[test]
    fn a_dts_file_lists_and_plays_as_5_1() {
        let shape = Shape { rate: 48_000, amode: 9, lfe: 2, blocks: 16, frame_bytes: 1006 };
        let frames = 400;
        let bytes: Vec<u8> = (0..frames).flat_map(|k| synth::frame(shape, k)).collect();
        let want = synth::decoded(shape, frames);
        let path = tmp("song.dts");
        std::fs::write(&path, &bytes).unwrap();
        assert!(crate::library::AUDIO_EXTENSIONS.contains(&"dts"));

        let (info, cover) = scan_file(&path).unwrap();
        assert!(cover.is_none());
        assert_eq!((info.format.as_str(), info.channels, info.sample_rate, info.bits, info.lossless), (FILE_FORMAT, 6, 48_000, None, false));
        assert_eq!(info.duration, (frames * 512) as f64 / 48_000.0);
        assert_eq!(info.title, path.file_stem().unwrap().to_string_lossy());

        let t = crate::open_file(&path, DsdMode::Pcm).unwrap();
        assert_eq!((t.channels, t.sample_rate, t.bits_per_sample, t.lossy), (6, 48_000, None, true));
        assert_eq!(t.layout, vec![FrontLeft, FrontRight, FrontCenter, Lfe, SideLeft, SideRight]);
        assert_eq!(all(&t), want);

        // A seek, between frames and inside one.
        for at in [96_000, 100_000] {
            let t = crate::open_file_at(&path, DsdMode::Pcm, at as f64 / 48_000.0).unwrap();
            plays_from(&t, at, &want);
        }
        // A CUE sheet's track of it: seconds 1 to 2.
        let range = Range { start: 75, end: Some(150) };
        let t = crate::open_file(Path::new(&track_path(path.to_str().unwrap(), range)), DsdMode::Pcm).unwrap();
        assert_eq!(all(&t), want[48_000 * 6..96_000 * 6]);

        // Not DTS after all.
        std::fs::write(&path, vec![0x5au8; 100_000]).unwrap();
        assert!(scan_file(&path).is_err());
        assert!(crate::open_file(&path, DsdMode::Pcm).is_err());
        let _ = std::fs::remove_file(&path);
    }

    /// What the library and the player make of real files: every file in
    /// $BITSPRING_DTS_SAMPLES. Ignored by default.
    #[test]
    #[ignore]
    fn real_files() {
        let dir = std::env::var("BITSPRING_DTS_SAMPLES").expect("BITSPRING_DTS_SAMPLES");
        for e in std::fs::read_dir(dir).unwrap() {
            let p = e.unwrap().path();
            if !crate::library::is_audio(&p) {
                continue;
            }
            let started = std::time::Instant::now();
            let (i, _) = scan_file(&p).unwrap();
            let scanned = started.elapsed().as_secs_f64();
            let t = crate::open_file(&p, DsdMode::Pcm).unwrap();
            let pcm = all(&t);
            let n = pcm.len() / t.channels;
            let peak = pcm.iter().fold(0f32, |m, &x| m.max(x.abs()));
            eprintln!(
                "{}: library {} {} ch {} Hz {:?} bit {:.2} s lossless {} (scan {scanned:.2} s) | plays {} ch {} lossy {} {} frames, peak {peak:.3}, in {:.2} s",
                p.file_name().unwrap().to_string_lossy(),
                i.format,
                i.channels,
                i.sample_rate,
                i.bits,
                i.duration,
                i.lossless,
                t.channels,
                crate::channels::name(&t.layout),
                t.lossy,
                n,
                started.elapsed().as_secs_f64()
            );
        }
    }
}
