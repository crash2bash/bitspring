//! DTS audio: `.dts` files, and DTS-CD — a DTS stream hidden in the samples of ordinary 16-bit
//! stereo PCM (a CD, and the FLAC, WAV, APE… ripped from it; or IEC 61937, what a DVD player
//! sends over S/PDIF, recorded), which plays as loud noise unless it is decoded.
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
    sniff_pcm(rate, |feed| if crate::lossless::is_lossless_extra(path) { crate::lossless::pcm16(path, feed) } else { crate::decode::pcm16(path, feed) })
        .inspect_err(|e| log::debug!("no PCM to look for DTS in: {e:#}"))
        .ok()
        .flatten()
}

/// [`sniff_file`] of what `source` holds (a file inside an archive), for the formats the PCM
/// decoders read (`ext` its extension).
pub(crate) fn sniff_source(source: Box<dyn symphonia::core::io::MediaSource>, ext: &str, rate: u32) -> Option<Found> {
    let mut hint = symphonia::core::formats::probe::Hint::new();
    hint.with_extension(ext);
    sniff_pcm(rate, |feed| crate::decode::pcm16_of(source, &hint, feed))
        .inspect_err(|e| log::debug!("no PCM to look for DTS in: {e:#}"))
        .ok()
        .flatten()
}

/// [`sniff_file`] of the PCM `read` hands its feeder, from the start.
fn sniff_pcm(rate: u32, read: impl FnOnce(&mut dyn FnMut(&[i16]) -> bool) -> Result<()>) -> Result<Option<Found>> {
    let mut s = Sniffer::new();
    let mut verdict = Verdict::Undecided;
    let mut feed = |pcm: &[i16]| {
        verdict = s.feed(pcm);
        verdict == Verdict::Undecided
    };
    read(&mut feed)?;
    if verdict == Verdict::Undecided {
        verdict = s.end();
    }
    Ok(match verdict {
        Verdict::Dts(packing, header) if header.sample_rate == rate => Some(Found { packing, header }),
        _ => None,
    })
}

/// [`sniff_track`] for a file read through `read` (one on a share or a media server).
pub(crate) fn sniff_track_with(track: &Track, read: impl FnOnce(&mut dyn FnMut(&[i16]) -> bool) -> Result<()>) -> Option<Found> {
    if !may_hide_dts(track.sample_rate, track.channels, track.bits_per_sample, track.lossy) || track.float {
        return None;
    }
    let found = sniff_pcm(track.sample_rate, read).inspect_err(|e| log::debug!("no PCM to look for DTS in: {e:#}")).ok()??;
    log::info!("DTS in PCM ({:?}, {} ch at {} Hz)", found.packing, found.channels(), found.header.sample_rate);
    Some(found)
}

/// A file's PCM as the DTS stream it hides, for a track opened on it: what it decodes to,
/// when it does.
pub(crate) fn sniff_track(path: &Path, track: &Track) -> Option<Found> {
    if !may_hide_dts(track.sample_rate, track.channels, track.bits_per_sample, track.lossy) || track.float {
        return None;
    }
    let found = sniff_file(path, track.sample_rate)?;
    // (No path: this goes into the output log a tester sends, see log_ring.)
    log::info!("DTS in PCM ({:?}, {} ch at {} Hz)", found.packing, found.channels(), found.header.sample_rate);
    Some(found)
}

/// The PCM of a DTS-CD turned into what its DTS stream decodes to, on the way into the track:
/// 16-bit stereo in, the stream's channels out, one frame out for every frame in (a little
/// later: a DTS frame decodes once all of it is in), never more.
pub(crate) struct Cd {
    stream: Stream,
    found: Found,
    bytes: Vec<u8>,
    /// Stereo frames fed so far, and frames put out.
    fed: u64,
    put: u64,
    out: Vec<f32>,
    /// What decoded past the PCM fed so far, held back until the PCM gets there: a frame can
    /// take less PCM than it plays for (IEC 61937 pads it out after), and the PCM can end
    /// before the padding. Dropped once the PCM has ended.
    ahead: Vec<f32>,
    ended: bool,
}

impl Cd {
    pub(crate) fn new(found: Found, track: &mut Track) -> Self {
        found.shape(track);
        track.format = Some(CD_FORMAT);
        // Four bytes (two 16-bit samples) per frame of PCM.
        Self { stream: Stream::new(found.packing, found.channels(), 0, 1, 4), found, bytes: Vec::new(), fed: 0, put: 0, out: Vec::new(), ahead: Vec::new(), ended: false }
    }

    /// `out` (behind what was held back) put out up to the PCM fed so far.
    fn put_out(&mut self) -> &[f32] {
        let ch = self.found.channels();
        let room = self.fed.saturating_sub(self.put) as usize;
        let n = self.out.len() / ch;
        if n > room {
            let past = self.out.split_off(room * ch);
            if !self.ended {
                self.ahead = past;
            }
        }
        self.put += n.min(room) as u64;
        &self.out
    }

    /// What was held back, first in `out`.
    fn start_out(&mut self) {
        self.out.clear();
        self.out.append(&mut self.ahead);
    }

    /// PCM frames to decode before a seek point (a couple of DTS frames).
    pub(crate) fn pre_roll(&self) -> usize {
        PRE_ROLL_FRAMES * self.found.header.samples()
    }

    fn feed(&mut self, words: impl Iterator<Item = i16>) -> &[f32] {
        self.bytes.clear();
        self.bytes.extend(words.flat_map(i16::to_le_bytes));
        self.fed += self.bytes.len() as u64 / 4;
        self.start_out();
        self.stream.feed(&self.bytes, &mut self.out);
        self.put_out()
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
        self.start_out();
        self.stream.feed(&[], &mut self.out);
        self.put_out()
    }

    /// The PCM ended: the rest, up to as many frames as went in (the first part; the others
    /// while [`pending`](Self::pending)).
    pub(crate) fn finish(&mut self) -> &[f32] {
        self.ended = true;
        self.start_out();
        self.stream.finish(self.fed, &mut self.out);
        self.put_out()
    }
}

// ---------------------------------------------------------------------------------------------
// .dts files
// ---------------------------------------------------------------------------------------------

/// A `.dts` file, from its first frames.
///
/// The file's frames can differ in size, and a DTS-HD file has an extension (its lossless or
/// high-resolution part, which isn't decoded) after every core frame: so the bytes a frame
/// takes are known only on average, from the frames looked at. Where that is every frame the
/// file has, the length is exact; else it, and where a seek lands, are as close as the
/// average gets (exact for a file whose frames are all alike, back to back).
#[derive(Debug, Clone)]
pub struct Info {
    pub found: Found,
    /// Where its first frame is.
    first: u64,
    /// `span` bytes from the first frame on hold `span_frames` frames.
    span: u64,
    span_frames: u64,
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

    /// About where the frame that holds `sample` starts (a frame starts at or after it), and
    /// its first sample.
    fn frame_of(&self, sample: u64) -> (u64, u64) {
        let per = self.found.header.samples() as u64;
        let k = sample / per;
        let offset = (k as u128 * self.span as u128 / self.span_frames as u128).min(u64::MAX as u128) as u64;
        (self.first.saturating_add(offset), k * per)
    }
}

/// Bytes of a `.dts` file looked at for its first frame (past any junk or tag in front).
const PROBE_BYTES: u64 = 1 << 20;
/// Most bytes between one frame's end and the next frame of a `.dts` file: room for a DTS-HD
/// extension (at its highest bit rate, for the longest frames).
const MAX_GAP: u64 = 1 << 18;

pub fn probe(path: &Path) -> Result<Info> {
    let mut f = File::open(path).with_context(|| format!("open {}", path.display()))?;
    let len = f.metadata()?.len();
    let mut head = Vec::new();
    (&mut f).take(PROBE_BYTES + 2 * (dts_core::MAX_FRAME_BYTES as u64 + MAX_GAP)).read_to_end(&mut head)?;
    let whole = head.len() as u64 >= len;
    // The first frame the next one alike follows (right after it, or after an extension), and
    // the frames alike after it, each following the one before: the start of the run, its last
    // frame (where it starts and ends), its frames and their samples. (A short file's one frame
    // is a run too.)
    let mut framer = dts_core::Framer::at(0, None);
    framer.push(&head);
    let mut run: Option<(u64, Packing, Header)> = None;
    let (mut last, mut end, mut count, mut samples) = (0u64, 0u64, 0u64, 0u64);
    let mut broken = false;
    while let Some(fr) = framer.next_frame() {
        let follows = run.is_some_and(|(_, p, h)| p == fr.packing && h.channels() == fr.header.channels() && h.sample_rate == fr.header.sample_rate && fr.offset <= end + MAX_GAP);
        if follows {
            (last, end, count, samples) = (fr.offset, fr.offset + fr.packed_len as u64, count + 1, samples + fr.header.samples() as u64);
            continue;
        }
        if count > 1 {
            // The run is confirmed: what comes after it (damage, a stream of another kind) is
            // left to playback.
            broken = true;
            break;
        }
        if fr.offset > PROBE_BYTES {
            run = None;
            break;
        }
        run = Some((fr.offset, fr.packing, fr.header));
        (last, end, count, samples) = (fr.offset, fr.offset + fr.packed_len as u64, 1, fr.header.samples() as u64);
    }
    let (first, packing, header) = run.ok_or_else(|| anyhow!("no DTS audio found"))?;
    let per = header.samples() as u64;
    // The bytes a frame takes: on average from one frame of the run to the next.
    let (span, span_frames) = if count > 1 { (last - first, count - 1) } else { (end - first, 1) };
    // The length: the run's, where it is the whole file; else the file's bytes at that rate.
    let frames = if whole && !broken { samples } else { ((len - first) as u128 * span_frames as u128 / span.max(1) as u128) as u64 * per };
    Ok(Info { found: Found { packing, header }, first, span: span.max(1), span_frames, frames })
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
pub fn open_range_at(path: &Path, range: Option<crate::cue::Range>, start_secs: f64, meta: TrackMeta) -> Result<Arc<Track>> {
    let (track, start, mut job) = prepare(path, range, start_secs, meta)?;
    let track = Arc::new(track.starting_at(start).windowed(WINDOW_BYTES));
    let mine = track.clone();
    std::thread::Builder::new().name("hifi-dts".into()).spawn(move || {
        let _guard = crate::decode::FinishOnPanic(&mine);
        let result = job.run(&mine, || Arc::strong_count(&mine) > 1);
        mine.finish(result.err().map(|e| format!("{e:#}")));
    })?;
    Ok(track)
}

/// A whole `.dts` file, decoded before returning (CLI tools, tests).
pub(crate) fn load(path: &Path) -> Result<Track> {
    let (track, _, mut job) = prepare(path, None, 0.0, TrackMeta::default())?;
    let result = job.run(&track, || true);
    track.finish(result.err().map(|e| format!("{e:#}")));
    Ok(track)
}

/// Decoding a `.dts` file, or a part of it, from a point on.
struct Job {
    file: File,
    stream: Stream,
    channels: usize,
    /// Samples per channel to drop first (the pre-roll), and to put out after them.
    skip: usize,
    left: usize,
    /// Where the part ends (None: with the stream).
    end: Option<u64>,
}

/// The track for [`open_range_at`]'s arguments (the sample it starts at, for
/// [`Track::starting_at`]), and the decoding that fills it.
fn prepare(path: &Path, range: Option<crate::cue::Range>, start_secs: f64, mut meta: TrackMeta) -> Result<(Track, usize, Job)> {
    let info = probe(path)?;
    let rate = info.sample_rate();
    if rate > crate::decode::MAX_PCM_RATE {
        bail!("DTS: implausible sample rate {rate} Hz");
    }
    // (The file's length can be an estimate: the stream plays to its end, or to the end of
    // the part, whatever the estimate.)
    let first = range.map_or(0, |r| r.start_at(rate) as u64);
    let end = range.and_then(|r| r.len_at(rate)).map(|len| first.saturating_add(len as u64));
    let length = end.unwrap_or(info.frames).saturating_sub(first);
    let start = ((start_secs.max(0.0) * rate as f64) as u64).min(length);
    let from = (first + start).saturating_sub(PRE_ROLL_FRAMES as u64 * info.found.header.samples() as u64);
    let (offset, sample) = info.frame_of(from);
    let skip = (first + start - sample) as usize;
    let left = end.map_or(usize::MAX, |end| (end - first - start).min(usize::MAX as u64) as usize);
    if meta.cover.is_none() {
        meta.cover = crate::decode::folder_cover(path);
    }
    let mut track = Track::new(rate, info.found.channels(), None, true, meta, length as usize);
    info.found.shape(&mut track);
    let mut file = File::open(path).with_context(|| format!("open {}", path.display()))?;
    file.seek(SeekFrom::Start(offset))?;
    let channels = info.found.channels();
    let stream = Stream::framed(info.found.packing, channels, info.first).starting(offset, sample);
    Ok((track, start as usize, Job { file, stream, channels, skip, left, end }))
}

impl Job {
    /// Decode into `track` up to the end, or until `alive` says nobody wants more.
    fn run(&mut self, track: &Track, alive: impl Fn() -> bool) -> Result<()> {
        let ch = self.channels;
        let mut buf = vec![0u8; 1 << 16];
        let mut pcm: Vec<f32> = Vec::new();
        let (mut at_end, mut finished) = (false, false);
        while self.left > 0 {
            if !track.make_room(&alive) {
                return Ok(());
            }
            pcm.clear();
            if self.stream.pending() {
                self.stream.feed(&[], &mut pcm);
            } else if at_end {
                // A part that ends past the stream: silence to its end.
                let Some(end) = self.end.filter(|_| !finished) else { break };
                finished = true;
                self.stream.finish(end, &mut pcm);
            } else {
                let n = self.file.read(&mut buf)?;
                if n == 0 {
                    at_end = true;
                    continue;
                }
                self.stream.feed(&buf[..n], &mut pcm);
            }
            let frames = pcm.len() / ch;
            let s = self.skip.min(frames);
            self.skip -= s;
            let n = (frames - s).min(self.left);
            self.left -= n;
            if n > 0 && !track.push(&pcm[s * ch..(s + n) * ch]) {
                return Ok(());
            }
        }
        Ok(())
    }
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
            assert_eq!((t.channels, t.bits_per_sample, t.lossy, t.format), (6, None, true, Some(CD_FORMAT)));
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

    /// A WAV (or FLAC) of IEC 61937 bursts, what a DVD player sends over S/PDIF: each frame
    /// plays from where its burst starts (behind the two samples of its preamble), and the
    /// track is as long as the PCM.
    #[test]
    fn dts_in_iec_61937_bursts_lists_and_plays_as_5_1() {
        let shape = Shape { rate: 48_000, amode: 9, lfe: 2, blocks: 16, frame_bytes: 1006 };
        let frames = 200;
        let pcm = synth::iec_pcm(shape, frames);
        assert_eq!(pcm.len(), frames * 512 * 2);
        let mut want = vec![0.0; 2 * 6];
        want.extend(synth::decoded(shape, frames));
        want.truncate(frames * 512 * 6);
        for (name, write) in [("iec.wav", write_wav as fn(&Path, u32, &[i16])), ("iec.flac", write_flac)] {
            let path = tmp(name);
            write(&path, 48_000, &pcm);
            let (info, _) = scan_file(&path).unwrap();
            assert_eq!((info.format.as_str(), info.channels, info.sample_rate, info.bits, info.lossless), (CD_FORMAT, 6, 48_000, None, false), "{name}");
            let t = crate::open_file(&path, DsdMode::Pcm).unwrap();
            assert_eq!((t.channels, t.lossy), (6, true));
            assert_eq!(all(&t), want, "{name}");
            let t = crate::open_file_at(&path, DsdMode::Pcm, 1.0).unwrap();
            plays_from(&t, 48_000, &want);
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
            assert_eq!((t.channels, t.bits_per_sample, t.lossy, t.format), (2, Some(16), false, None));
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
        // Decoded whole at once (the command line's `info`).
        let t = crate::load_track(&path).unwrap();
        assert_eq!((t.channels, t.sample_rate, t.error()), (6, 48_000, None));
        assert_eq!(all(&t), want);

        // Not DTS after all.
        std::fs::write(&path, vec![0x5au8; 100_000]).unwrap();
        assert!(scan_file(&path).is_err());
        assert!(crate::open_file(&path, DsdMode::Pcm).is_err());
        assert!(crate::load_track(&path).is_err());
        let _ = std::fs::remove_file(&path);
    }

    /// A DTS-HD file's bytes: `frames` core frames of `shape`, each of its own size (the ones of
    /// a variable bit rate), and after each an extension substream of its own size.
    fn dts_hd(shape: Shape, frames: usize) -> Vec<u8> {
        let mut rng = synth::noise(9);
        let mut bytes = Vec::new();
        for k in 0..frames {
            bytes.extend(synth::frame(Shape { frame_bytes: shape.frame_bytes + k % 7 * 50, ..shape }, k));
            let n = 100 + rng.next().unwrap() as usize % 1900;
            bytes.extend([0x64, 0x58, 0x20, 0x25]);
            bytes.extend(rng.by_ref().take(n).map(|x| x as u8));
        }
        bytes
    }

    /// How many samples later than `want` (frames of `ch` channels from 0) what `track` holds
    /// is, when it is the same sound shifted by whole DTS frames of `per` samples.
    fn shift_of(track: &Track, want: &[f32], per: usize) -> Option<i64> {
        let ch = track.channels;
        assert!(track.wait_for(usize::MAX, Duration::from_secs(30)));
        let from = track.held_from();
        (-80i64..=80).find(|d| {
            let at = |f: usize| (f as i64 + d * per as i64) as usize * ch;
            (from..track.frames()).all(|f| (0..ch).all(|c| want.get(at(f) + c).is_some_and(|w| (track.sample(f, c) - w).abs() < 1e-6)))
                && (from as i64 + d * per as i64) >= 0
                && track.frames() as i64 + d * per as i64 == (want.len() / ch) as i64
        })
    }

    /// A DTS-HD file (an extension after every core frame) whose core frames differ in size:
    /// its core plays, every frame right after the one before, from the first frame on.
    #[test]
    fn a_dts_hd_file_plays_its_core() {
        let shape = Shape { rate: 48_000, amode: 9, lfe: 2, blocks: 16, frame_bytes: 1006 };
        // Short enough to be looked at whole (its length exact), and longer (an estimate).
        for frames in [300, 2000] {
            let bytes = dts_hd(shape, frames);
            let want = synth::decoded(shape, frames);
            let path = tmp(&format!("hd-{frames}.dts"));
            std::fs::write(&path, &bytes).unwrap();
            let (info, _) = scan_file(&path).unwrap();
            assert_eq!((info.format.as_str(), info.channels, info.sample_rate), (FILE_FORMAT, 6, 48_000));
            let secs = (frames * 512) as f64 / 48_000.0;
            if bytes.len() < PROBE_BYTES as usize {
                assert_eq!(info.duration, secs);
            } else {
                assert!((info.duration / secs - 1.0).abs() < 0.03, "{} s for {secs} s", info.duration);
            }

            let t = crate::open_file(&path, DsdMode::Pcm).unwrap();
            assert_eq!(t.channels, 6);
            let got = all(&t);
            assert_eq!(got.len(), frames * 512 * 6, "{frames} frames");
            assert_eq!(got, want, "{frames} frames");

            // A seek lands near the time asked for, on a frame, and plays on from there.
            let at = 5 * 48_000 + 100;
            let t = crate::open_file_at(&path, DsdMode::Pcm, at as f64 / 48_000.0).unwrap();
            let d = shift_of(&t, &want, 512).expect("not the stream's sound from a frame on");
            assert!(d.unsigned_abs() * 512 < 48_000 / 4, "{d} frames off");
            let _ = std::fs::remove_file(&path);
        }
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
