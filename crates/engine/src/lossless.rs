//! Lossless formats the decoder library doesn't cover: Monkey's Audio (.ape), WavPack (.wv)
//! and True Audio (.tta). Each is decoded frame by frame in a thread of its own into a
//! [`Track`], like everything else, so playback, gapless joins and seeking work the same.
//!
//! The decoders are pure Rust (ape-decoder, wavicle, oxideav-tta), each checked against the
//! reference decoders by its authors and here against ffmpeg (tests below and in
//! `examples/`): the samples come out exactly as they went in.

use std::fs::File;
use std::io::{self, BufReader, Read, Seek, SeekFrom};
use std::path::Path;
use std::sync::Arc;

use anyhow::{Context, Result, anyhow, bail};

use symphonia::core::io::MediaSource;

use crate::decode::{Track, TrackMeta, WINDOW_BYTES};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Ape,
    WavPack,
    Tta,
}

impl Kind {
    pub fn of(path: &Path) -> Option<Self> {
        let ext = path.extension()?.to_str()?.to_ascii_lowercase();
        Some(match ext.as_str() {
            "ape" => Self::Ape,
            "wv" => Self::WavPack,
            "tta" => Self::Tta,
            _ => return None,
        })
    }

    /// As the user knows it.
    pub fn name(self) -> &'static str {
        match self {
            Self::Ape => "APE",
            Self::WavPack => "WavPack",
            Self::Tta => "TTA",
        }
    }
}

pub fn is_lossless_extra(path: &Path) -> bool {
    Kind::of(path).is_some()
}

/// What a file holds, from its header and tags.
#[derive(Debug, Clone)]
pub struct Info {
    pub kind: Kind,
    pub sample_rate: u32,
    pub channels: usize,
    pub bits: u32,
    /// 32-bit float samples (WavPack can carry them), not integers.
    pub float: bool,
    /// Frames (samples per channel).
    pub frames: u64,
    pub meta: TrackMeta,
}

impl Info {
    pub fn duration_secs(&self) -> f64 {
        self.frames as f64 / self.sample_rate.max(1) as f64
    }
}

/// A decoder that hands out blocks of interleaved integer samples from a starting frame.
trait Source: Send {
    /// Start at `frame`; returns how many frames of the first block to drop to land on it.
    fn seek(&mut self, frame: u64) -> Result<usize>;
    /// The next block, or None at the end.
    fn next(&mut self) -> Result<Option<Vec<i32>>>;
}

pub fn probe(path: &Path) -> Result<Info> {
    let kind = Kind::of(path).ok_or_else(|| anyhow!("not an APE, WavPack or TTA file"))?;
    let (info, _) = open_source(path, kind)?;
    Ok(info)
}

/// A file's length (frames, sample rate) from its header alone, neither its tags nor its audio
/// read: APE's header (and seek table), WavPack's first block header, TTA's stream header.
/// None when the header doesn't say (a WavPack file of unknown length or an unusual rate).
pub(crate) fn header_length(path: &Path) -> Option<(u64, u32)> {
    match Kind::of(path)? {
        Kind::Ape => {
            let dec = ape_decoder::ApeDecoder::new(BufReader::new(File::open(path).ok()?)).ok()?;
            let i = dec.info();
            Some((i.total_samples, i.sample_rate))
        }
        Kind::WavPack => {
            // The first block, past any junk or tag in front of it.
            let mut head = Vec::new();
            File::open(path).ok()?.take(64 << 10).read_to_end(&mut head).ok()?;
            let at = head.windows(4).position(|w| w == b"wvpk")?;
            let h = wavicle::BlockHeader::parse(&head[at..]).ok()?;
            (h.block_index == 0).then_some(())?;
            Some((h.total_samples?, h.flags.sample_rate()?))
        }
        Kind::Tta => {
            let mut f = File::open(path).ok()?;
            let skip = leading_tag(&mut f);
            f.seek(SeekFrom::Start(skip)).ok()?;
            let mut b = [0u8; 22];
            f.read_exact(&mut b).ok()?;
            if &b[..4] != b"TTA1" {
                return None;
            }
            let rate = u32::from_le_bytes(b[10..14].try_into().unwrap());
            let total = u32::from_le_bytes(b[14..18].try_into().unwrap());
            Some((total as u64, rate))
        }
    }
}

/// Bytes of the ID3v2 tag a file starts with (10 bytes, a syncsafe size, and a footer when
/// flagged), or 0.
fn leading_tag(f: &mut File) -> u64 {
    let mut b = [0u8; 10];
    if f.read_exact(&mut b).is_err() || &b[..3] != b"ID3" {
        return 0;
    }
    let size = b[6..10].iter().fold(0u64, |n, &x| n << 7 | (x & 0x7f) as u64);
    10 + size + if b[5] & 0x10 != 0 { 10 } else { 0 }
}

/// Formats played straight from a source elsewhere (a share, a media server): each frame of
/// an APE file is found by the table in its header. The others are read whole.
pub(crate) fn streams(ext: &str) -> bool {
    ext.eq_ignore_ascii_case("ape")
}

/// The length in seconds of the APE file `source` holds, by its header.
pub(crate) fn source_seconds(source: Box<dyn MediaSource>) -> Option<f64> {
    let dec = ape_decoder::ApeDecoder::new(Elsewhere::new(source)).ok()?;
    let i = dec.info();
    (i.sample_rate > 0).then(|| i.total_samples as f64 / i.sample_rate as f64)
}

fn open_source(path: &Path, kind: Kind) -> Result<(Info, Box<dyn Source>)> {
    let mut meta = read_tags(path).unwrap_or_default();
    if meta.cover.is_none() {
        meta.cover = crate::decode::folder_cover(path);
    }
    let (mut info, source) = open_audio(path, kind, None)?;
    info.meta = meta;
    Ok((info, source))
}

/// The audio of a file, its tags left unread. `head`: only so many bytes of a WavPack or TTA
/// file (otherwise read whole) past an ID3v2 tag in front, for what its start decodes to; the
/// blocks or frames cut off at the end are left out.
fn open_audio(path: &Path, kind: Kind, head: Option<u64>) -> Result<(Info, Box<dyn Source>)> {
    let read = || -> Result<Vec<u8>> {
        let Some(n) = head else { return std::fs::read(path).with_context(|| format!("open {}", path.display())) };
        let mut f = File::open(path).with_context(|| format!("open {}", path.display()))?;
        // (A cover in it can take megabytes.)
        let tag = leading_tag(&mut f);
        f.seek(SeekFrom::Start(tag))?;
        let mut bytes = Vec::new();
        f.take(n).read_to_end(&mut bytes)?;
        Ok(bytes)
    };
    let meta = TrackMeta::default();
    match kind {
        Kind::Ape => {
            let file = BufReader::new(File::open(path).with_context(|| format!("open {}", path.display()))?);
            let (info, ape) = Ape::open(file)?;
            Ok((info, Box::new(ape)))
        }
        Kind::WavPack => {
            let w = WavPack::new(read()?)?;
            let info = Info { kind, sample_rate: w.rate, channels: w.channels, bits: w.bits, float: w.float, frames: w.frames, meta };
            Ok((info, Box::new(w)))
        }
        Kind::Tta => {
            let mut t = Tta::new(read()?)?;
            if head.is_some() {
                t.count = t.whole_frames();
            }
            let h = t.header();
            let info = Info { kind, sample_rate: h.sample_rate, channels: h.channels as usize, bits: h.bits_per_sample as u32, float: false, frames: h.total_samples as u64, meta };
            Ok((info, Box::new(t)))
        }
    }
}

/// Open for playback from `start_secs`; decoding runs on in the background.
pub fn open_at(path: &Path, start_secs: f64) -> Result<Arc<Track>> {
    open_range_at(path, None, start_secs, TrackMeta::default())
}

/// [`open_at`] for one track of an image (a CUE sheet's): `start_secs` counts from the start
/// of that part, decoding stops at its end, and the sheet's tags (`meta`) win over the file's.
pub fn open_range_at(path: &Path, range: Option<crate::cue::Range>, start_secs: f64, meta: TrackMeta) -> Result<Arc<Track>> {
    let kind = Kind::of(path).ok_or_else(|| anyhow!("not an APE, WavPack or TTA file"))?;
    let (info, source) = open_source(path, kind)?;
    play(info, source, range, start_secs, meta, |track, _| crate::dts::sniff_track(path, track))
}

/// [`open_range_at`] for an APE file read through `source` as it plays (one on a share or a
/// media server). `cover`: where to get a picture if neither `meta` nor the file has one.
pub(crate) fn open_source_at(source: Box<dyn MediaSource>, range: Option<crate::cue::Range>, start_secs: f64, mut meta: TrackMeta, cover: Option<crate::CoverFallback>) -> Result<Arc<Track>> {
    let mut source = Elsewhere::new(source);
    let tags = read_tags_of(&mut source).unwrap_or_default();
    // The file's own picture is its own; one from elsewhere is asked for only without it.
    if meta.cover.is_none() && tags.cover.is_none() {
        meta.cover = cover.and_then(|f| f());
    }
    let (mut info, mut ape) = Ape::open(source)?;
    info.meta = tags;
    ape.keep_first = crate::dts::may_hide_dts(info.sample_rate, info.channels, Some(info.bits), false);
    play(info, Box::new(ape), range, start_secs, meta, |track, source| {
        crate::dts::sniff_track_with(track, |feed| feed_pcm16(source, feed))
    })
}

/// Play what `source` decodes to (see [`open_range_at`]). `sniff` looks for DTS hidden in its
/// PCM; it may read from the source.
fn play(
    info: Info,
    mut source: Box<dyn Source>,
    range: Option<crate::cue::Range>,
    start_secs: f64,
    meta: TrackMeta,
    sniff: impl FnOnce(&Track, &mut dyn Source) -> Option<crate::dts::Found>,
) -> Result<Arc<Track>> {
    let kind = info.kind;
    if info.channels == 0 || info.sample_rate == 0 || !(8..=32).contains(&info.bits) {
        bail!("{}: implausible format ({} Hz, {} ch, {} bit)", kind.name(), info.sample_rate, info.channels, info.bits);
    }
    // The part of the file that is the track, in frames.
    let rate = info.sample_rate;
    let first = range.map_or(0, |r| r.start_at(rate) as u64).min(info.frames);
    let end = range.and_then(|r| r.len_at(rate)).map_or(info.frames, |len| (first + len as u64).min(info.frames));
    let length = end - first;
    let start = ((start_secs.max(0.0) * rate as f64) as u64).min(length);
    let mut left = (length - start) as usize;
    let file_meta = info.meta.clone();
    let meta = TrackMeta {
        title: meta.title.or(file_meta.title),
        artist: meta.artist.or(file_meta.artist),
        album: meta.album.or(file_meta.album),
        album_artist: meta.album_artist.or(file_meta.album_artist),
        genre: meta.genre.or(file_meta.genre),
        year: meta.year.or(file_meta.year),
        track_number: meta.track_number.or(file_meta.track_number),
        disc_number: meta.disc_number.or(file_meta.disc_number),
        cover: meta.cover.or(file_meta.cover),
        gain: if range.is_some() { file_meta.gain.of_image() } else { file_meta.gain },
    };
    let mut track = Track::new(rate, info.channels, Some(info.bits), false, meta, length as usize);
    track.float = info.float;
    // DTS hidden in the PCM (DTS-CD): the track is what the DTS stream decodes to. Decoding
    // then starts a little ahead of the point, for the DTS decoder to settle.
    let mut cd = sniff(&track, &mut *source).map(|found| crate::dts::Cd::new(found, &mut track));
    let back = cd.as_ref().map_or(0, |cd| (cd.pre_roll() as u64).min(first + start));
    let mut skip = source.seek(first + start - back)? + back as usize;
    let track = Arc::new(track.starting_at(start as usize).windowed(WINDOW_BYTES));
    let mine = track.clone();
    let scale = 1.0 / (1u64 << (info.bits - 1)) as f32;
    let float = info.float;
    let ch = track.channels;
    std::thread::Builder::new().name("hifi-lossless".into()).spawn(move || {
        let _guard = crate::decode::FinishOnPanic(&mine);
        let mut pcm: Vec<f32> = Vec::new();
        let result = (|| -> Result<()> {
            let mut ended = false;
            while left > 0 {
                if !mine.make_room(|| Arc::strong_count(&mine) > 1) {
                    return Ok(());
                }
                pcm.clear();
                // (A DTS-CD's long silences come a part at a time.)
                let pending = cd.as_mut().filter(|cd| cd.pending());
                let block = match pending {
                    Some(cd) => {
                        pcm.extend_from_slice(cd.drain());
                        Some(Vec::new())
                    }
                    None if ended => break,
                    None => source.next()?,
                };
                ended |= block.is_none();
                match (&mut cd, &block) {
                    (Some(_), Some(block)) if block.is_empty() => {}
                    (Some(cd), Some(block)) => pcm.extend_from_slice(cd.feed_i32(block)),
                    (Some(cd), None) => pcm.extend_from_slice(cd.finish()),
                    (None, Some(block)) if float => pcm.extend(block.iter().map(|&v| f32::from_bits(v as u32))),
                    (None, Some(block)) => pcm.extend(block.iter().map(|&v| v as f32 * scale)),
                    (None, None) => {}
                }
                let frames = pcm.len() / ch;
                let s = skip.min(frames);
                skip -= s;
                let n = (frames - s).min(left);
                left -= n;
                // What the file's samples hold, from those that are the track's (an image's
                // other tracks share its blocks).
                if let (None, Some(block)) = (&cd, &block) {
                    let part = s * ch..(s + n) * ch;
                    if float {
                        mine.note_f32([&pcm[part]]);
                    } else {
                        mine.note_int32([&block[part]]);
                    }
                }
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

/// Bytes of a WavPack or TTA file [`pcm16`] reads: its first blocks or frames (a second of CD
/// audio is a few hundred kilobytes).
const PCM16_PREFIX: u64 = 4 << 20;

/// A 16-bit file's PCM from the start as 16-bit samples (interleaved), to `each` in the pieces
/// it decodes in, until `each` has had enough (returns false) or the file (or the part of it
/// read, [`PCM16_PREFIX`]) ends.
pub(crate) fn pcm16(path: &Path, each: impl FnMut(&[i16]) -> bool) -> Result<()> {
    pcm16_within(path, PCM16_PREFIX, each)
}

/// [`pcm16`] from the first `head` bytes of a WavPack or TTA file, whose blocks or frames
/// decode on their own (an APE file is read as far as it takes).
fn pcm16_within(path: &Path, head: u64, mut each: impl FnMut(&[i16]) -> bool) -> Result<()> {
    let kind = Kind::of(path).ok_or_else(|| anyhow!("not an APE, WavPack or TTA file"))?;
    let (_, mut source) = open_audio(path, kind, Some(head))?;
    feed_pcm16(&mut *source, &mut each)
}

/// What `source` goes on to decode to, as [`pcm16`] hands it on.
fn feed_pcm16(source: &mut dyn Source, each: &mut dyn FnMut(&[i16]) -> bool) -> Result<()> {
    let mut pcm: Vec<i16> = Vec::new();
    while let Some(block) = source.next()? {
        pcm.clear();
        pcm.extend(block.iter().map(|&v| v.clamp(-32768, 32767) as i16));
        if !each(&pcm) {
            break;
        }
    }
    Ok(())
}

// ---------------------------------------------------------------------------------------------
// Monkey's Audio
// ---------------------------------------------------------------------------------------------

/// A file on a share or a media server, as the APE decoder needs it read. It takes a frame's
/// bytes in one call, and all of them (a source gives what it has at hand); and it goes a few
/// bytes back from the end of one frame for the next, which would be a new request each time.
struct Elsewhere {
    source: Box<dyn MediaSource>,
    pos: u64,
    /// What was read last, and where in the file it starts. The source stands at its end.
    held: Vec<u8>,
    held_at: u64,
}

impl Elsewhere {
    /// Asked of the source in one go.
    const PIECE: usize = 64 << 10;
    /// Kept of what was read before, for the way back.
    const KEEP: usize = 4 << 10;

    fn new(source: Box<dyn MediaSource>) -> Self {
        // (Where the source stands isn't known: the first read goes to its place.)
        Self { source, pos: 0, held: Vec::new(), held_at: u64::MAX }
    }

    fn held_end(&self) -> u64 {
        self.held_at.saturating_add(self.held.len() as u64)
    }

    /// Hold the bytes at `pos`; false at the end of the file.
    fn fetch(&mut self) -> io::Result<bool> {
        if self.pos == self.held_end() {
            let old = self.held.len().saturating_sub(Self::KEEP);
            self.held.drain(..old);
            self.held_at += old as u64;
        } else {
            self.held.clear();
            self.held_at = u64::MAX;
            self.source.seek(SeekFrom::Start(self.pos))?;
            self.held_at = self.pos;
        }
        let from = self.held.len();
        self.held.resize(from + Self::PIECE, 0);
        let got = loop {
            match self.source.read(&mut self.held[from..]) {
                Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
                got => break got,
            }
        };
        self.held.truncate(from + *got.as_ref().unwrap_or(&0));
        if got.is_err() {
            // Where that left the source isn't known.
            self.held.clear();
            self.held_at = u64::MAX;
        }
        Ok(got? > 0)
    }
}

impl Read for Elsewhere {
    /// Fills `out`, short only at the end of the file.
    fn read(&mut self, out: &mut [u8]) -> io::Result<usize> {
        let mut done = 0;
        while done < out.len() {
            if !(self.held_at..self.held_end()).contains(&self.pos) && !self.fetch()? {
                break;
            }
            let held = &self.held[(self.pos - self.held_at) as usize..];
            let n = held.len().min(out.len() - done);
            out[done..done + n].copy_from_slice(&held[..n]);
            done += n;
            self.pos += n as u64;
        }
        Ok(done)
    }
}

impl Seek for Elsewhere {
    fn seek(&mut self, to: SeekFrom) -> io::Result<u64> {
        self.pos = match to {
            SeekFrom::Start(n) => Some(n),
            SeekFrom::Current(d) => self.pos.checked_add_signed(d),
            SeekFrom::End(d) => self.source.byte_len().and_then(|l| l.checked_add_signed(d)),
        }
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "can't seek there"))?;
        Ok(self.pos)
    }
}

struct Ape<R: Read + Seek> {
    dec: ape_decoder::ApeDecoder<R>,
    next: u32,
    bytes: usize,
    unsigned8: bool,
    /// Whether to keep the file's first frame while it is the last decoded: read to look for
    /// DTS, then played, it isn't fetched twice.
    keep_first: bool,
    first: Option<Vec<i32>>,
}

impl<R: Read + Seek> Ape<R> {
    fn open(file: R) -> Result<(Info, Self)> {
        let dec = ape_decoder::ApeDecoder::new(file).map_err(|e| anyhow!("APE: {e}"))?;
        let i = dec.info().clone();
        if i.is_floating_point {
            bail!("APE: floating-point files aren't supported");
        }
        let info = Info {
            kind: Kind::Ape,
            sample_rate: i.sample_rate,
            channels: i.channels as usize,
            bits: i.bits_per_sample as u32,
            float: false,
            frames: i.total_samples,
            meta: TrackMeta::default(),
        };
        Ok((info, Self { dec, next: 0, bytes: i.bytes_per_sample as usize, unsigned8: i.bits_per_sample == 8 && !i.is_signed_8bit, keep_first: false, first: None }))
    }
}

impl<R: Read + Seek + Send> Source for Ape<R> {
    fn seek(&mut self, frame: u64) -> Result<usize> {
        if frame == 0 {
            self.next = 0;
            return Ok(0);
        }
        let p = self.dec.seek(frame).map_err(|e| anyhow!("APE: {e}"))?;
        self.next = p.frame_index;
        Ok(p.skip_samples as usize)
    }

    fn next(&mut self) -> Result<Option<Vec<i32>>> {
        if self.next >= self.dec.total_frames() {
            return Ok(None);
        }
        if self.next == 0
            && let Some(first) = self.first.take()
        {
            self.next = 1;
            return Ok(Some(first));
        }
        let raw = self.dec.decode_frame(self.next).map_err(|e| anyhow!("APE frame {}: {e}", self.next))?;
        self.next += 1;
        let b = self.bytes;
        let block: Vec<i32> = raw
            .chunks_exact(b)
                .map(|s| match b {
                    1 if self.unsigned8 => s[0] as i32 - 128,
                    1 => s[0] as i8 as i32,
                    2 => i16::from_le_bytes([s[0], s[1]]) as i32,
                    3 => ((s[2] as i32) << 24 | (s[1] as i32) << 16 | (s[0] as i32) << 8) >> 8,
                    _ => i32::from_le_bytes([s[0], s[1], s[2], s[3]]),
                })
                .collect();
        self.first = (self.keep_first && self.next == 1).then(|| block.clone());
        Ok(Some(block))
    }
}

// ---------------------------------------------------------------------------------------------
// WavPack
// ---------------------------------------------------------------------------------------------

/// The file in memory, cut into its blocks (each decodes on its own).
struct WavPack {
    bytes: Vec<u8>,
    /// (byte range, first frame, frames) of each block that carries audio.
    blocks: Vec<(std::ops::Range<usize>, u64, u32)>,
    next: usize,
    rate: u32,
    channels: usize,
    bits: u32,
    float: bool,
    frames: u64,
}

impl WavPack {
    fn new(bytes: Vec<u8>) -> Result<Self> {
        let mut blocks = Vec::new();
        let mut at = 0;
        let mut total = None;
        while at + wavicle::block::HEADER_LEN <= bytes.len() {
            if &bytes[at..at + 4] != b"wvpk" {
                // Tags (APEv2, ID3v1) at the end, or garbage: look for the next block.
                match bytes[at + 1..].windows(4).position(|w| w == b"wvpk") {
                    Some(p) => at += 1 + p,
                    None => break,
                }
                continue;
            }
            let h = wavicle::BlockHeader::parse(&bytes[at..]).map_err(|e| anyhow!("WavPack: {e}"))?;
            let len = h.block_len();
            if at + len > bytes.len() {
                break;
            }
            if h.block_index == 0 && total.is_none() {
                total = h.total_samples;
            }
            if h.block_samples > 0 {
                blocks.push((at..at + len, h.block_index, h.block_samples));
            }
            at += len;
        }
        let first = blocks.first().ok_or_else(|| anyhow!("WavPack: no audio"))?;
        // The format, from decoding the first block.
        let d = wavicle::decode_stream(&bytes[first.0.clone()]).map_err(|e| anyhow!("WavPack: {e}"))?;
        let frames = total.unwrap_or_else(|| blocks.iter().map(|b| b.1 + b.2 as u64).max().unwrap_or(0));
        // The bits actually used: the header gives the container width (16/24/32).
        Ok(Self { rate: d.sample_rate, channels: d.channels as usize, bits: d.bits_per_sample, float: d.is_float, frames, bytes, blocks, next: 0 })
    }
}

impl Source for WavPack {
    fn seek(&mut self, frame: u64) -> Result<usize> {
        let i = self.blocks.iter().rposition(|b| b.1 <= frame).unwrap_or(0);
        self.next = i;
        Ok((frame - self.blocks[i].1.min(frame)) as usize)
    }

    fn next(&mut self) -> Result<Option<Vec<i32>>> {
        let Some((range, ..)) = self.blocks.get(self.next).cloned() else { return Ok(None) };
        self.next += 1;
        let d = wavicle::decode_stream(&self.bytes[range]).map_err(|e| anyhow!("WavPack: {e}"))?;
        Ok(Some(d.samples))
    }
}

// ---------------------------------------------------------------------------------------------
// True Audio
// ---------------------------------------------------------------------------------------------

/// The file in memory; the decoder (which borrows it) is made for each frame.
struct Tta {
    bytes: Vec<u8>,
    next: usize,
    count: usize,
}

impl Tta {
    fn new(bytes: Vec<u8>) -> Result<Self> {
        let count = oxideav_tta::Decoder::new(&bytes).map_err(|e| anyhow!("TTA: {e}"))?.frames.len();
        Ok(Self { bytes, next: 0, count })
    }

    fn header(&self) -> oxideav_tta::StreamHeader {
        oxideav_tta::Decoder::new(&self.bytes).expect("parsed in new").header
    }

    /// The frames from the start that lie whole in the bytes (all of them, in a whole file).
    fn whole_frames(&self) -> usize {
        let d = oxideav_tta::Decoder::new(&self.bytes).expect("parsed in new");
        d.frames.iter().take_while(|f| f.file_offset + f.disk_size as u64 <= self.bytes.len() as u64).count()
    }
}

impl Source for Tta {
    fn seek(&mut self, frame: u64) -> Result<usize> {
        if frame == 0 {
            return Ok(0);
        }
        let d = oxideav_tta::Decoder::new(&self.bytes).map_err(|e| anyhow!("TTA: {e}"))?;
        let p = d.seek_to_sample(frame).map_err(|e| anyhow!("TTA: {e}"))?;
        self.next = p.frame_index;
        Ok(p.sample_offset_in_frame as usize)
    }

    fn next(&mut self) -> Result<Option<Vec<i32>>> {
        if self.next >= self.count {
            return Ok(None);
        }
        let d = oxideav_tta::Decoder::new(&self.bytes).map_err(|e| anyhow!("TTA: {e}"))?;
        let samples = d.decode_frame_at(self.next).map_err(|e| anyhow!("TTA frame {}: {e}", self.next))?;
        self.next += 1;
        Ok(Some(samples))
    }
}

// ---------------------------------------------------------------------------------------------
// Tags
// ---------------------------------------------------------------------------------------------

/// APEv2 tags (all three formats use them), else ID3v2 (some TTA files).
pub(crate) fn read_tags(path: &Path) -> Result<TrackMeta> {
    read_tags_of(&mut File::open(path)?)
}

/// [`read_tags`] of what `f` holds.
fn read_tags_of<R: Read + Seek>(mut f: &mut R) -> Result<TrackMeta> {
    let mut m = TrackMeta::default();
    if let Some(tag) = ape_decoder::read_tag(&mut f).ok().flatten() {
        let text = |k: &str| tag.get(k).map(|s| s.trim().to_string()).filter(|s| !s.is_empty());
        m.title = text("Title");
        m.artist = text("Artist");
        m.album = text("Album");
        m.album_artist = text("Album Artist").or_else(|| text("AlbumArtist"));
        m.genre = text("Genre");
        m.year = text("Year").or_else(|| text("Date")).map(|y| y.chars().take(4).collect());
        m.track_number = text("Track").and_then(|t| t.split('/').next()?.trim().parse().ok());
        m.disc_number = text("Disc").and_then(|t| t.split('/').next()?.trim().parse().ok());
        if let Some(field) = tag.field("Cover Art (front)") {
            // "<description>\0<image bytes>"
            if let Some(nul) = field.value.iter().position(|&b| b == 0) {
                let img = field.value[nul + 1..].to_vec();
                let mime = if img.starts_with(b"\x89PNG") { "image/png" } else { "image/jpeg" };
                if !img.is_empty() {
                    m.cover = Some((mime.to_string(), img));
                }
            }
        }
    }
    if m.title.is_none() {
        f.seek(SeekFrom::Start(0))?;
        if let Some(id3) = ape_decoder::read_id3v2(&mut f).ok().flatten() {
            let clean = |v: Option<String>| v.map(|s| s.trim().to_string()).filter(|s| !s.is_empty());
            // (Put right by themselves: APE tags are UTF-8.)
            let mut own = TrackMeta { title: clean(id3.title()), artist: clean(id3.artist()), album: clean(id3.album()), genre: clean(id3.genre()), ..Default::default() };
            crate::cyrillic::fix(&mut own);
            m.title = own.title;
            m.artist = m.artist.take().or(own.artist);
            m.album = m.album.take().or(own.album);
            m.genre = m.genre.take().or(own.genre);
            m.year = m.year.take().or_else(|| clean(id3.year()).map(|y| y.chars().take(4).collect()));
            m.track_number = m.track_number.or_else(|| clean(id3.track()).and_then(|t| t.split('/').next()?.trim().parse().ok()));
        }
    }
    Ok(m)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A file on a server: gives what is left of a piece of `PIECE` bytes at a time, as a share's
    /// does, and counts what is asked of it (bytes given, jumps).
    struct Far<R> {
        file: R,
        len: u64,
        pos: u64,
        seen: Arc<[std::sync::atomic::AtomicU64; 2]>,
    }

    impl<R: Read + Seek> Far<R> {
        const PIECE: u64 = 10_007;

        fn new(mut file: R) -> (Self, Arc<[std::sync::atomic::AtomicU64; 2]>) {
            let len = file.seek(SeekFrom::End(0)).unwrap();
            file.seek(SeekFrom::Start(0)).unwrap();
            let seen = Arc::new([const { std::sync::atomic::AtomicU64::new(0) }; 2]);
            (Self { file, len, pos: 0, seen: seen.clone() }, seen)
        }
    }

    impl<R: Read + Seek> Read for Far<R> {
        fn read(&mut self, out: &mut [u8]) -> io::Result<usize> {
            let left = (Self::PIECE - self.pos % Self::PIECE) as usize;
            let n = out.len().min(left);
            let n = self.file.read(&mut out[..n])?;
            self.pos += n as u64;
            self.seen[0].fetch_add(n as u64, std::sync::atomic::Ordering::Relaxed);
            Ok(n)
        }
    }

    impl<R: Read + Seek> Seek for Far<R> {
        fn seek(&mut self, to: SeekFrom) -> io::Result<u64> {
            self.pos = self.file.seek(to)?;
            self.seen[1].fetch_add(1, std::sync::atomic::Ordering::Relaxed);
            Ok(self.pos)
        }
    }

    impl<R: Read + Seek + Send + Sync> MediaSource for Far<R> {
        fn is_seekable(&self) -> bool {
            true
        }
        fn byte_len(&self) -> Option<u64> {
            Some(self.len)
        }
    }

    #[test]
    fn a_file_elsewhere_is_read_in_full_and_without_jumping_about() {
        let bytes: Vec<u8> = (0..400_000u32).map(|i| ((i * 7919) >> 5) as u8).collect();
        let (far, seen) = Far::new(io::Cursor::new(bytes.clone()));
        let mut f = Elsewhere::new(Box::new(far));
        // As the decoder takes frames: each in one read, from a few bytes before the last's end.
        let mut at = 0;
        while at < bytes.len() {
            let from = at.saturating_sub(7);
            f.seek(SeekFrom::Start(from as u64)).unwrap();
            let mut frame = vec![0; 90_001];
            let n = f.read(&mut frame).unwrap();
            assert_eq!(n, frame.len().min(bytes.len() - from), "all of it, or up to the end");
            assert!(frame[..n] == bytes[from..from + n]);
            at = from + n;
        }
        assert_eq!(f.read(&mut [0; 8]).unwrap(), 0, "the end");
        assert_eq!(seen[1].load(std::sync::atomic::Ordering::Relaxed), 1, "straight through");
        // From anywhere, and by the file's end.
        f.seek(SeekFrom::End(-5)).unwrap();
        let mut tail = Vec::new();
        f.read_to_end(&mut tail).unwrap();
        assert_eq!(tail, bytes[bytes.len() - 5..]);
        f.seek(SeekFrom::Start(123)).unwrap();
        let mut b = [0; 3];
        f.read_exact(&mut b).unwrap();
        assert_eq!(b, bytes[123..126]);
    }

    /// An APE tag without a title, and an ID3 one in Windows-1251: what the first says is kept
    /// as it is, and doesn't keep the second from being put right.
    #[test]
    fn id3_tags_are_put_right_apart_from_the_ape_ones() {
        let garbled = crate::cyrillic::tests::garbled;
        let latin = |s: &str| s.chars().map(|c| c as u8).collect::<Vec<u8>>();
        let mut bytes = crate::cyrillic::tests::mp3(&[("TIT2", &latin(&garbled("Песня"))), ("TPE1", &latin(&garbled("Кино"))), ("TALB", &latin(&garbled("Ночь")))]);
        let mut tag = ape_decoder::ApeTag::new();
        tag.set("Artist", "ÀÉÎ Björk Sigur Rós");
        bytes.extend(tag.to_bytes());
        let m = read_tags_of(&mut io::Cursor::new(bytes)).unwrap();
        assert_eq!([m.title, m.artist, m.album].map(Option::unwrap), ["Песня", "ÀÉÎ Björk Sigur Rós", "Ночь"]);
    }

    /// Each APE file in $BITSPRING_LOSSLESS_SAMPLES played from a server comes out as it does
    /// from the disk: from its start and from the middle, tags and length too; and it starts
    /// long before all of it is read. Ignored by default.
    #[test]
    #[ignore]
    fn ape_from_a_server_plays_as_from_the_disk() {
        let dir = std::env::var("BITSPRING_LOSSLESS_SAMPLES").expect("BITSPRING_LOSSLESS_SAMPLES");
        let samples = |t: &Arc<Track>, from: usize| {
            let end = from + 10 * t.sample_rate as usize;
            while t.ready_frames() < end && !t.is_complete() {
                std::thread::sleep(std::time::Duration::from_millis(2));
            }
            (from..end).flat_map(|f| (0..t.channels).map(move |c| (f, c))).map(|(f, c)| t.sample(f, c)).collect::<Vec<f32>>()
        };
        let mut n = 0;
        for p in std::fs::read_dir(dir).unwrap().map(|e| e.unwrap().path()).filter(|p| Kind::of(p) == Some(Kind::Ape)) {
            let size = std::fs::metadata(&p).unwrap().len();
            for secs in [0.0, 61.7] {
                let (far, seen) = Far::new(File::open(&p).unwrap());
                let t = crate::decode::open_seekable_at(Box::new(far), Some("ape"), secs, TrackMeta::default(), None, None).unwrap();
                let from = (secs * t.sample_rate as f64) as usize;
                while t.ready_frames() <= from && !t.is_complete() {
                    std::thread::sleep(std::time::Duration::from_millis(1));
                }
                let [read, jumps] = [0, 1].map(|i| seen[i].load(std::sync::atomic::Ordering::Relaxed));
                eprintln!("{:?} from {secs} s: sound after {read} of {size} bytes, {jumps} jumps", p.file_name().unwrap());
                assert!(jumps < 12);
                let disk = open_at(&p, secs).unwrap();
                assert_eq!((t.meta.title.as_ref(), t.sample_rate, t.frames()), (disk.meta.title.as_ref(), disk.sample_rate, disk.frames()));
                let (a, b) = (samples(&t, from), samples(&disk, from));
                assert!(a == b, "the same samples");
                assert!(a.iter().any(|&v| v != 0.0));
                assert!(t.error().is_none());
            }
            let (far, _) = Far::new(File::open(&p).unwrap());
            let (frames, rate) = header_length(&p).unwrap();
            assert_eq!(crate::library::source_header_duration(Box::new(far), Some("APE")), Some(frames as f64 / rate as f64));
            n += 1;
        }
        assert!(n > 0, "no APE files there");
    }

    /// What the library makes of each sample file (tags, format). Ignored by default.
    #[test]
    #[ignore]
    fn library_reads_the_samples() {
        let dir = std::env::var("BITSPRING_LOSSLESS_SAMPLES").expect("BITSPRING_LOSSLESS_SAMPLES");
        for e in std::fs::read_dir(dir).unwrap() {
            let p = e.unwrap().path();
            let (t, cover) = crate::library::scan_file(&p).unwrap();
            eprintln!("{} | {} | {:?} | {:?} | {:?} | {} Hz {:?} bit | {:.1} s | cover {}", t.format, t.title, t.artist, t.album, t.track_number, t.sample_rate, t.bits, t.duration, cover.is_some());
        }
    }

    /// Decode every file in $BITSPRING_LOSSLESS_SAMPLES with us and with ffmpeg: the samples
    /// must match exactly (whole file, and from a point in the middle). Ignored by default.
    #[test]
    #[ignore]
    fn matches_ffmpeg() {
        let dir = std::env::var("BITSPRING_LOSSLESS_SAMPLES").expect("BITSPRING_LOSSLESS_SAMPLES");
        for e in std::fs::read_dir(dir).unwrap() {
            let p = e.unwrap().path();
            if Kind::of(&p).is_none() || p.file_name().unwrap().to_string_lossy().starts_with('.') {
                continue;
            }
            let info = probe(&p).unwrap();
            let (fmt, codec) = if info.float { ("f32le", "pcm_f32le") } else { ("s32le", "pcm_s32le") };
            let out = std::process::Command::new("ffmpeg")
                .args(["-v", "error", "-i"])
                .arg(&p)
                .args(["-f", fmt, "-acodec", codec, "-"])
                .output()
                .unwrap();
            let want: Vec<i32> = out
                .stdout
                .chunks_exact(4)
                .map(|b| i32::from_le_bytes([b[0], b[1], b[2], b[3]]))
                .map(|v| if info.float { v } else { v >> (32 - info.bits) })
                .collect();
            for start in [0.0, 1.5] {
                let t = open_at(&p, start).unwrap();
                let from = (start * info.sample_rate as f64) as usize;
                // The first minute (a long file is held in a window, not whole).
                let n = (want.len() / info.channels - from).min(60 * info.sample_rate as usize);
                assert!(t.wait_for(from + n, std::time::Duration::from_secs(120)), "{}", p.display());
                assert_eq!(t.error(), None, "{}", p.display());
                assert_eq!(info.frames as usize, want.len() / info.channels, "{}: length", p.display());
                let full = (1u64 << (info.bits - 1)) as f64;
                let float = info.float;
                let got: Vec<i32> = (from..from + n)
                    .flat_map(|f| (0..info.channels).map(move |c| (f, c)))
                    .map(|(f, c)| if float { t.sample(f, c).to_bits() as i32 } else { (t.sample(f, c) as f64 * full).round() as i32 })
                    .collect();
                let want = &want[from * info.channels..(from + n) * info.channels];
                if got != want {
                    let i = got.iter().zip(want).position(|(a, b)| a != b).unwrap_or(0);
                    eprintln!("first diff at {i}: ours {:?} ffmpeg {:?}", got[i..i + 4].iter().map(|v| f32::from_bits(*v as u32)).collect::<Vec<_>>(), want[i..i + 4].iter().map(|v| f32::from_bits(*v as u32)).collect::<Vec<_>>());
                }
                assert_eq!(got.len(), want.len(), "{} from {start}", p.display());
                assert!(got == want, "{} from {start}: samples differ", p.display());
            }
            eprintln!("ok {} ({} Hz, {} bit, {} ch, {:.1} s)", p.display(), info.sample_rate, info.bits, info.channels, info.duration_secs());
        }
    }

    /// A DTS-CD as TTA lists and plays as 5.1; looking for it reads only the file's start: the
    /// frames that lie whole in it, and no error for the one cut off.
    #[test]
    fn a_tta_is_looked_at_from_its_start() {
        use crate::dts_core::tests::{CD, cd_pcm, decoded};
        let dir = std::env::temp_dir().join(format!("bitspring-lossless-tta-dts-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let (lead, frames) = (141, 100);
        let pcm: Vec<i32> = cd_pcm(lead, frames).iter().map(|&s| s as i32).collect();
        let cd = dir.join("cd.tta");
        std::fs::write(&cd, oxideav_tta::encode(&pcm, 2, 16, 44_100).unwrap()).unwrap();
        let (info, _) = crate::library::scan_file(&cd).unwrap();
        assert_eq!((info.format.as_str(), info.channels), (crate::dts::CD_FORMAT, 6));
        let t = crate::open_file(&cd, crate::dsd::DsdMode::Pcm).unwrap();
        assert!(t.wait_for(usize::MAX, std::time::Duration::from_secs(30)));
        let mut want = vec![0.0; lead * 6];
        want.extend(decoded(CD, frames));
        assert_eq!((t.channels, t.frames()), (6, want.len() / 6));
        assert!((0..t.frames()).all(|f| (0..6).all(|c| t.sample(f, c) == want[f * 6 + c])));

        // Three seconds of music (three TTA frames of about a second), read up to the middle
        // of the second frame: the first, whole.
        let music: Vec<i32> = (0..3 * 44_100 * 2).map(|i| (i % 2000 - 1000) * 7).collect();
        let coded = oxideav_tta::encode(&music, 2, 16, 44_100).unwrap();
        let tta = oxideav_tta::Decoder::new(&coded).unwrap();
        let (first, second) = (&tta.frames[0], &tta.frames[1]);
        let p = dir.join("music.tta");
        std::fs::write(&p, &coded).unwrap();
        let mut got: Vec<i16> = Vec::new();
        pcm16_within(&p, second.file_offset + second.disk_size as u64 / 2, |s| {
            got.extend_from_slice(s);
            true
        })
        .unwrap();
        assert_eq!(got.len(), first.sample_count as usize * 2);
        assert!(got.iter().zip(&music).all(|(&a, &b)| a as i32 == b));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    /// A DTS-CD as TTA behind an ID3v2 tag bigger than what is read of the audio's start (a
    /// large cover in it): the stream is still found, the track still 5.1.
    #[test]
    fn a_big_tag_in_front_of_a_tta_is_skipped() {
        let dir = std::env::temp_dir().join(format!("bitspring-lossless-tta-tag-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let pcm: Vec<i32> = crate::dts_core::tests::cd_pcm(141, 12).iter().map(|&s| s as i32).collect();
        let size = PCM16_PREFIX as usize + 100_000;
        let mut bytes = b"ID3\x03\x00\x00".to_vec();
        bytes.extend([21, 14, 7, 0].map(|s| (size >> s) as u8 & 0x7f));
        bytes.resize(10 + size, 0);
        bytes.extend(oxideav_tta::encode(&pcm, 2, 16, 44_100).unwrap());
        let p = dir.join("cd.tta");
        std::fs::write(&p, bytes).unwrap();
        assert_eq!(header_length(&p), Some((pcm.len() as u64 / 2, 44_100)));
        let (info, _) = crate::library::scan_file(&p).unwrap();
        assert_eq!((info.format.as_str(), info.channels), (crate::dts::CD_FORMAT, 6));
        let t = crate::open_file(&p, crate::dsd::DsdMode::Pcm).unwrap();
        assert!(t.wait_for(usize::MAX, std::time::Duration::from_secs(30)));
        assert_eq!((t.channels, t.frames(), t.error()), (6, pcm.len() / 2, None));
        assert!((0..t.frames()).any(|f| t.sample(f, 0) != 0.0));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    /// What a CUE track's 32-bit samples hold comes from its own samples, not the neighbours'
    /// that share its blocks: an image of a second with an empty low byte, a second with a full
    /// one, and another with an empty one.
    #[test]
    fn a_cue_track_measures_its_own_samples() {
        let dir = std::env::temp_dir().join(format!("bitspring-lossless-cue-bits-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let samples: Vec<i32> = (0..3 * 44_100 * 2).map(|i| ((i % 2000 - 1000) << 16) + (i / (44_100 * 2) == 1) as i32).collect();
        let p = dir.join("image.wv");
        let params = wavicle::EncodeParams { channels: 2, sample_rate: 44_100, bits_per_sample: 32 };
        std::fs::write(&p, wavicle::encode_int(params, &samples).unwrap()).unwrap();
        // (The seconds' bounds lie inside its blocks.)
        let mut parts = Vec::new();
        for (k, want) in [(0, 24), (1, 32), (2, 24)] {
            let range = crate::cue::Range { start: k * 75, end: (k < 2).then_some(k * 75 + 75) };
            let t = crate::open_file(Path::new(&crate::cue::track_path(p.to_str().unwrap(), range)), crate::dsd::DsdMode::Pcm).unwrap();
            assert!(t.wait_for(usize::MAX, std::time::Duration::from_secs(30)));
            assert_eq!((t.frames(), t.error()), (44_100, None));
            parts.push((t.significant_bits(), Some(want)));
        }
        assert!(parts.iter().all(|(got, want)| got == want), "{parts:?}");
        std::fs::remove_dir_all(&dir).unwrap();
    }

    /// WavPack's and TTA's lengths come from their headers (a tag in front of TTA skipped), and
    /// agree with what decoding finds.
    #[test]
    fn lengths_from_the_header_alone() {
        let dir = std::env::temp_dir().join(format!("bitspring-lossless-length-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let samples: Vec<i32> = (0..2 * 44_100).map(|i| (i % 200 - 100) * 50).collect();
        let wv = dir.join("a.wv");
        let params = wavicle::EncodeParams { channels: 2, sample_rate: 44_100, bits_per_sample: 16 };
        std::fs::write(&wv, wavicle::encode_int(params, &samples).unwrap()).unwrap();
        let tta = dir.join("a.tta");
        let coded = oxideav_tta::encode(&samples, 2, 16, 44_100).unwrap();
        std::fs::write(&tta, &coded).unwrap();
        let tagged = dir.join("tagged.tta");
        let mut v = b"ID3\x04\x00\x00\x00\x00\x00\x05".to_vec();
        v.extend([0u8; 5]);
        v.extend(&coded);
        std::fs::write(&tagged, v).unwrap();
        for p in [&wv, &tta, &tagged] {
            assert_eq!(header_length(p), Some((44_100, 44_100)), "{}", p.display());
            assert_eq!(probe(p).unwrap().frames, 44_100, "{}", p.display());
            assert_eq!(crate::library::header_duration(p), Some(1.0), "{}", p.display());
        }
        std::fs::write(&wv, b"").unwrap();
        assert_eq!(header_length(&wv), None);
        std::fs::remove_dir_all(&dir).unwrap();
    }
}

#[cfg(test)]
mod images {
    /// A folder with an image and a CUE sheet ($BITSPRING_CUE_FOLDER): the library lists the
    /// sheet's tracks, and track 2 plays exactly that part of the image (vs ffmpeg).
    #[test]
    #[ignore]
    fn cue_tracks_of_an_image() {
        let dir = std::path::PathBuf::from(std::env::var("BITSPRING_CUE_FOLDER").expect("BITSPRING_CUE_FOLDER"));
        let r = crate::library::scan(std::slice::from_ref(&dir), &[], &[], |_, _| {}, |_, _| {});
        assert!(r.failed.is_empty(), "{:?}", r.failed);
        for t in &r.tracks {
            eprintln!("{} | {} | {:?} | {:.1} s", t.path.rsplit('/').next().unwrap(), t.title, t.artist, t.duration);
        }
        let two = r.tracks.iter().find(|t| t.track_number == Some(2) && t.path.contains("#cue:")).expect("a track 2");
        let (file, Some(range)) = crate::cue::split(&two.path) else { panic!("not a CUE track") };
        let info = super::probe(std::path::Path::new(file)).unwrap();
        let start = range.start_at(info.sample_rate) as f64 / info.sample_rate as f64;
        let out = std::process::Command::new("ffmpeg")
            .args(["-v", "error", "-i", file, "-ss", &format!("{start:.6}"), "-t", "10", "-f", "f32le", "-acodec", "pcm_f32le", "-"])
            .output()
            .unwrap();
        let want: Vec<f32> = out.stdout.chunks_exact(4).map(|b| f32::from_le_bytes([b[0], b[1], b[2], b[3]])).collect();
        let t = crate::open_file(std::path::Path::new(&two.path), crate::dsd::DsdMode::Pcm).unwrap();
        let n = want.len() / info.channels;
        assert!(t.wait_for(n, std::time::Duration::from_secs(60)));
        let got: Vec<f32> = (0..n).flat_map(|f| (0..info.channels).map(move |c| (f, c))).map(|(f, c)| t.sample(f, c)).collect();
        let off = got.iter().zip(&want).filter(|(a, b)| (*a - *b).abs() > 1e-6).count();
        assert_eq!(off, 0, "{} of {} samples differ", off, got.len());
        eprintln!("track 2 '{}': first 10 s identical to ffmpeg", two.title);
    }
}
