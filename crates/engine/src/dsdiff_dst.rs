//! DST-compressed DSDIFF (.dff), as most multichannel SACD rips come. DSDIFF 1.5 keeps the
//! sound data in a `DST ` chunk: an `FRTE` chunk (frame count, frames per second), then for
//! every frame a `DSTF` chunk with the coded frame, each optionally followed by a `DSTC` chunk
//! (its CRC). An optional top-level `DSTI` chunk indexes the frames (offset, length).
//!
//! A frame is 1/75 s (4704 bytes per channel at DSD64, as on SACD, 9408 at DSD128) and decodes
//! on its own, with the decoder forked from scarletbook's ([`crate::dst_dec`]), into the same
//! byte-interleaved layout as an uncompressed `DSD ` chunk. So a seek finds the frame's chunk
//! (through `DSTI` when it is there and agrees with the file, else by walking the chunk
//! headers, remembered per file) and decodes from there.

use std::fs::File;
use std::io::{BufReader, Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::sync::mpsc::{SyncSender, sync_channel};
use std::time::SystemTime;

use anyhow::{Result, anyhow, bail};

use crate::dsd::{DSD64, dsd_name, next_chunk};
use crate::dst_dec::{DstDecoder, FL64, MAX_FL};

/// DST frames per second: the only rate DST is defined for.
pub const FRAME_RATE: u16 = 75;
/// Most channels DST codes.
pub const MAX_CHANNELS: usize = crate::dst_dec::MAX_CHANNELS;
/// Largest coded frame we read at DSD64 (scarletbook's bound for SACD; a plain frame of 6
/// channels is 28 225 bytes), and as many times that as a frame is longer at higher rates. A
/// longer `DSTF` chunk plays as silence and is never read into memory.
const MAX_FRAME_64: u64 = 65_536;
/// Smallest `DSTF` chunk: its header and a 2-byte frame (shorter frames are invalid), so a
/// `DST ` chunk can't hold more frames than its size over this, whatever `FRTE` says.
const MIN_UNIT: u64 = 12 + 2;
/// What a frame that doesn't decode plays as: DSD silence (equal ones and zeros).
const SILENCE: u8 = 0x69;
/// Groups of frames the decoding thread may be ahead of the reader (12 groups of 2 frames:
/// 0.3 s, at most 680 kB for 6 channels of DSD64, as many times that as the rate is higher),
/// so DST decoding runs beside the PCM conversion.
const AHEAD: usize = 12;
/// Read buffer for the chunk walk. Small: a walk only needs each chunk's 12-byte header, and a
/// 6-channel frame is several times this long, so most of it is skipped, not read.
const WALK_BUF: usize = 4096;
/// Files whose frame tables are kept (a seek opens the track anew each time).
const TABLES_KEPT: usize = 4;

/// Where a DSDIFF file keeps its DST frames.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Dst {
    pub channels: usize,
    /// DSD bytes per channel in a frame: 1/75 s, 4704 at DSD64.
    pub frame_bytes: u64,
    /// The `DST ` chunk's body: [start, end), end clamped to the file.
    pub start: u64,
    pub end: u64,
    /// Frames to play: `FRTE`'s count, bounded by what the data can hold.
    pub frames: u64,
    /// The `DSTI` chunk's body and length (clamped to the file), when there is one.
    pub index: Option<(u64, u64)>,
}

impl Dst {
    /// The longest coded frame read.
    fn max_frame(&self) -> u64 {
        MAX_FRAME_64 * self.frame_bytes / FL64 as u64
    }
}

/// DSD bytes per channel in a DST frame of `rate` Hz, 1/75 s, for the rates DST frames exist
/// at: DSD64 (SACD's), and twice, 4 and 8 times that (DSD128 to DSD512, in DSDIFF files),
/// which DST codes the same way with longer frames.
pub fn frame_bytes(rate: u32) -> Option<u64> {
    let fl = rate as usize / (8 * FRAME_RATE as usize);
    (rate.is_multiple_of(DSD64) && (rate / DSD64).is_power_of_two() && fl <= MAX_FL).then_some(fl as u64)
}

/// The `DST ` chunk at `body` with `size` bytes (as its header says; it may run past the end
/// of a truncated file), of `channels` channels at `rate` Hz.
pub(crate) fn probe(f: &File, file_len: u64, body: u64, size: u64, rate: u32, channels: usize, index: Option<(u64, u64)>) -> Result<Dst> {
    let Some(frame_bytes) = frame_bytes(rate) else {
        bail!("DSDIFF: DST-compressed {} ({rate} Hz; DST frames exist for DSD64 to DSD512 of the 44.1 kHz family)", dsd_name(rate));
    };
    if !(1..=MAX_CHANNELS).contains(&channels) {
        bail!("DSDIFF: DST with {channels} channels (DST codes 1 to {MAX_CHANNELS})");
    }
    let end = body.saturating_add(size).min(file_len);
    let mut d = Dst { channels, frame_bytes, start: body, end, frames: 0, index };
    let mut c = Chunks::new(f.try_clone()?, body)?;
    // FRTE comes first in the chunk.
    let mut said = None;
    if let Some((id, at, n)) = c.header(body, end)?
        && &id == b"FRTE"
        && n >= 6
        && at + 6 <= end
    {
        let mut b = [0u8; 6];
        c.read(&mut b)?;
        let rate = u16::from_be_bytes([b[4], b[5]]);
        if rate != FRAME_RATE {
            bail!("DSDIFF: DST at {rate} frames per second (only {FRAME_RATE} exists)");
        }
        said = Some(u32::from_be_bytes(b[..4].try_into().unwrap()) as u64);
    }
    let truncated = body.checked_add(size).is_none_or(|e| e > file_len);
    d.frames = match said {
        // A whole file: trust the count (a library scan can't afford a walk over every
        // frame), within what the chunk can hold.
        Some(n) if !truncated => n.min((end - body) / MIN_UNIT),
        // A cut-off file, or no count: the frames that are there in full.
        _ => {
            let mut pos = body;
            let mut n = 0u64;
            while next_frame(&mut c, &mut pos, end)?.is_some() && said.is_none_or(|s| n < s) {
                n += 1;
            }
            n
        }
    };
    Ok(d)
}

/// The file read chunk by chunk, through a small buffer that survives short skips.
struct Chunks {
    r: BufReader<File>,
    pos: u64,
}

impl Chunks {
    fn new(f: File, at: u64) -> std::io::Result<Self> {
        let mut r = BufReader::with_capacity(WALK_BUF, f);
        r.seek(SeekFrom::Start(at))?;
        Ok(Chunks { r, pos: at })
    }

    fn goto(&mut self, at: u64) -> std::io::Result<()> {
        if at != self.pos {
            // Both are within the file, so far below i64::MAX.
            self.r.seek_relative(at as i64 - self.pos as i64)?;
            self.pos = at;
        }
        Ok(())
    }

    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<()> {
        self.r.read_exact(buf)?;
        self.pos += buf.len() as u64;
        Ok(())
    }

    /// The chunk header at `at` if it lies before `end`: (id, body, size), positioned at the body.
    fn header(&mut self, at: u64, end: u64) -> std::io::Result<Option<([u8; 4], u64, u64)>> {
        if at.saturating_add(12) > end {
            return Ok(None);
        }
        self.goto(at)?;
        let mut h = [0u8; 12];
        self.read(&mut h)?;
        Ok(Some((h[..4].try_into().unwrap(), at + 12, u64::from_be_bytes(h[4..].try_into().unwrap()))))
    }
}

/// The next `DSTF` chunk from `pos` on, before `end`: (its header's offset, frame length),
/// positioned at the frame, with `pos` moved past the chunk. `FRTE`, `DSTC` and anything else
/// is skipped. None at the end of the data, or where a frame runs past it (a cut-off file).
fn next_frame(c: &mut Chunks, pos: &mut u64, end: u64) -> std::io::Result<Option<(u64, u64)>> {
    while let Some((id, body, size)) = c.header(*pos, end)? {
        let at = *pos;
        // A size that overflows ends the walk; any other moves it forward.
        let Some(next) = next_chunk(body, size) else { return Ok(None) };
        *pos = next;
        if &id == b"DSTF" {
            return Ok((body + size <= end).then_some((at, size)));
        }
    }
    Ok(None)
}

/// Frame `k`'s `DSTF` chunk by the `DSTI` index, if the file has one and the entry points at a
/// `DSTF` chunk of the length it gives. The DSDIFF document can be read to mean the chunk's
/// header or its data (12 bytes on), and writers differ, so both are tried.
fn from_index(c: &mut Chunks, d: &Dst, k: u64) -> Option<u64> {
    let (body, len) = d.index?;
    if k.checked_add(1)?.checked_mul(12)? > len {
        return None;
    }
    c.goto(body + 12 * k).ok()?;
    let mut e = [0u8; 12];
    c.read(&mut e).ok()?;
    let off = u64::from_be_bytes(e[..8].try_into().unwrap());
    let size = u32::from_be_bytes(e[8..].try_into().unwrap()) as u64;
    [Some(off), off.checked_sub(12)].into_iter().flatten().find(|&at| {
        at >= d.start && matches!(c.header(at, d.end), Ok(Some((id, _, n))) if &id == b"DSTF" && n == size)
    })
}

/// Offsets of a file's `DSTF` chunks, as far as a walk has gone.
#[derive(Default)]
struct Walk {
    offsets: Vec<u64>,
    /// Where the walk goes on; None once it reached the end.
    next: Option<u64>,
}

/// A file's walk, for as long as the file stays the same.
struct Table {
    path: PathBuf,
    len: u64,
    modified: Option<SystemTime>,
    walk: Arc<Mutex<Walk>>,
}

/// The walks of the last few files. Held only to find or add one: a walk reads much of a file,
/// and a seek in another file shouldn't wait for it.
static TABLES: Mutex<Vec<Table>> = Mutex::new(Vec::new());

/// The walk of `path` as it is now (a new one when the file changed).
fn walk_of(path: &Path, d: &Dst) -> Result<Arc<Mutex<Walk>>> {
    let m = std::fs::metadata(path)?;
    let (len, modified) = (m.len(), m.modified().ok());
    let mut tables = TABLES.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(t) = tables.iter().find(|t| t.path == path && t.len == len && t.modified == modified) {
        return Ok(t.walk.clone());
    }
    if tables.len() >= TABLES_KEPT {
        tables.remove(0);
    }
    let walk = Arc::new(Mutex::new(Walk { offsets: Vec::new(), next: Some(d.start) }));
    tables.push(Table { path: path.to_path_buf(), len, modified, walk: walk.clone() });
    Ok(walk)
}

/// Frame `k`'s `DSTF` chunk by walking the chunk headers from the first frame. The walk is
/// remembered per file, so the next seek in the same track only walks on from where this one
/// stopped (with no index, that walk reads much of the file up to the frame).
fn from_walk(path: &Path, d: &Dst, k: u64) -> Result<Option<u64>> {
    let walk = walk_of(path, d)?;
    let mut t = walk.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(mut pos) = t.next.filter(|_| t.offsets.len() as u64 <= k) {
        let mut c = Chunks::new(File::open(path)?, pos)?;
        while t.offsets.len() as u64 <= k {
            match next_frame(&mut c, &mut pos, d.end)? {
                Some((at, _)) if (t.offsets.len() as u64) < d.frames => {
                    t.offsets.push(at);
                    t.next = Some(pos);
                }
                _ => {
                    t.next = None;
                    break;
                }
            }
        }
    }
    Ok(t.offsets.get(k as usize).copied())
}

/// Read the DSD from byte `from` of each channel on, as per-channel runs (MSB = oldest bit),
/// decoded on a thread of its own a little ahead of `sink`, which returns false to stop. A frame
/// that doesn't decode plays as silence; the stream ends at the last whole frame.
pub(crate) fn read_bitstream(path: &Path, d: &Dst, from: u64, mut sink: impl FnMut(&[Vec<u8>]) -> bool) -> Result<()> {
    let first = from / d.frame_bytes;
    if first >= d.frames {
        return Ok(());
    }
    let file = File::open(path)?;
    let start = if first == 0 {
        // From the start: no need for the index or a remembered walk.
        let mut c = Chunks::new(file.try_clone()?, d.start)?;
        next_frame(&mut c, &mut d.start.clone(), d.end)?.map(|(at, _)| at)
    } else {
        match from_index(&mut Chunks::new(file.try_clone()?, d.start)?, d, first) {
            Some(at) => Some(at),
            None => from_walk(path, d, first)?,
        }
    };
    let Some(start) = start else { return Ok(()) };
    let ch = d.channels;
    let lanes = crate::dst_dec::lanes(ch as u8).max(1);
    let (tx, rx) = sync_channel::<Vec<u8>>(AHEAD);
    let d = *d;
    std::thread::scope(|s| {
        let decoder = std::thread::Builder::new()
            .name("hifi-dst".into())
            .spawn_scoped(s, move || decode_frames(file, &d, start, first, lanes, tx))?;
        let mut skip = (from % d.frame_bytes) as usize;
        let mut out: Vec<Vec<u8>> = vec![Vec::new(); ch];
        for group in rx.iter() {
            // Interleaved → per channel.
            for (c, o) in out.iter_mut().enumerate() {
                o.clear();
                o.extend(group.iter().skip(skip * ch + c).step_by(ch));
            }
            skip = 0;
            if !sink(&out) {
                break;
            }
        }
        // Unblocks the decoder if it waits to hand on more.
        drop(rx);
        decoder.join().map_err(|_| anyhow!("DST decoder failed"))?
    })
}

/// Read and decode frames from the `DSTF` chunk at `start` (frame `first`) on, `lanes` at a time
/// (the decoder runs that many in lockstep, faster than one by one), and hand each group on
/// interleaved, until the last frame, the end of the data or the receiver hangs up.
fn decode_frames(file: File, d: &Dst, start: u64, first: u64, lanes: usize, tx: SyncSender<Vec<u8>>) -> Result<()> {
    let ch = d.channels;
    let frame_out = ch * d.frame_bytes as usize;
    let max_frame = d.max_frame();
    let mut c = Chunks::new(file, start)?;
    let mut pos = start;
    let mut left = d.frames - first;
    let mut number = first;
    let mut dec = DstDecoder::new(d.frame_bytes as usize);
    let mut coded: Vec<Vec<u8>> = vec![Vec::new(); lanes];
    let mut bad = 0u64;
    let mut more = true;
    while more && left > 0 {
        let mut n = 0;
        while n < lanes && left > 0 {
            let Some((_, size)) = next_frame(&mut c, &mut pos, d.end)? else {
                more = false;
                break;
            };
            let frame = &mut coded[n];
            frame.clear();
            // Too long to be a frame: left empty, which fails to decode below.
            if size <= max_frame {
                frame.resize(size as usize, 0);
                c.read(frame)?;
            }
            n += 1;
            left -= 1;
        }
        if n == 0 {
            break;
        }
        let mut out = vec![0u8; n * frame_out];
        let frames: Vec<&[u8]> = coded[..n].iter().map(|f| f.as_slice()).collect();
        let mut outs: Vec<&mut [u8]> = out.chunks_mut(frame_out).collect();
        for (i, r) in dec.decode_many(&frames, ch as u8, &mut outs).into_iter().enumerate() {
            if let Err(e) = r {
                if bad == 0 {
                    log::warn!("DST frame {} of {} doesn't decode ({e}): silence", number + i as u64, d.frames);
                }
                bad += 1;
                outs[i].fill(SILENCE);
            }
        }
        number += n as u64;
        if tx.send(out).is_err() {
            break;
        }
    }
    if bad > 1 {
        log::warn!("{bad} DST frames didn't decode");
    }
    Ok(())
}

/// The frame CRC of a `DSTC` chunk (DSDIFF 1.5, 8.4.6.1): the decoded frame, most significant
/// bit first, followed by 32 zero bits, divided by x^32 + x^31 + x^4 + 1; no initial value, no
/// final xor, no reflection. Written by [`crate::dsd::DstDffWriter`]; the reader skips `DSTC`
/// (DST decoding is exact, and a writer that got the CRC wrong shouldn't silence a good file).
pub fn crc(content: &[u8]) -> u32 {
    content.iter().fold(0u32, |r, &b| (r << 8) ^ CRC_TABLE[((r >> 24) as u8 ^ b) as usize])
}

const CRC_TABLE: [u32; 256] = {
    let mut t = [0u32; 256];
    let mut i = 0;
    while i < 256 {
        let mut r = (i as u32) << 24;
        let mut bit = 0;
        while bit < 8 {
            r = if r & 0x8000_0000 != 0 { (r << 1) ^ 0x8000_0011 } else { r << 1 };
            bit += 1;
        }
        t[i] = r;
        i += 1;
    }
    t
};

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dsd::{DsdMode, DstDffWriter, modulate, open_dsd, open_dsd_at, probe as probe_file, read_runs, write_dff};
    use std::sync::OnceLock;
    use std::time::Duration;

    /// Bytes per channel in a DSD64 frame.
    const FL: usize = FL64;
    const DSD128: u32 = 2 * DSD64;
    /// Frames in the test files (0.2 s).
    const FRAMES: usize = 15;

    fn tmp(name: &str) -> PathBuf {
        std::env::temp_dir().join(format!("bitspring-dst-test-{}-{name}", std::process::id()))
    }

    /// Bytes per channel in a frame at `rate`.
    fn fl(rate: u32) -> usize {
        frame_bytes(rate).unwrap() as usize
    }

    /// `ch` channels at `rate`, a different tone in each, exactly FRAMES frames long.
    fn bits(rate: u32, ch: usize) -> Vec<Vec<u8>> {
        let mut b = modulate(rate, ch, (FRAMES as f64 + 0.5) / 75.0, |c, t| 0.4 * (2.0 * std::f64::consts::PI * 700.0 * (c + 1) as f64 * t).sin());
        b.iter_mut().for_each(|c| c.truncate(FRAMES * fl(rate)));
        b
    }

    /// Frame `k` of `bits`, FRAMES frames long.
    fn frame_of(bits: &[Vec<u8>], k: usize) -> Vec<Vec<u8>> {
        let fl = bits[0].len() / FRAMES;
        bits.iter().map(|c| c[k * fl..(k + 1) * fl].to_vec()).collect()
    }

    /// Per-channel bits and the DST frames they code to.
    type Coded = (Vec<Vec<u8>>, Vec<Vec<u8>>);

    /// The DSD64 bits and their DST frames, encoded once per channel count (the encoder is
    /// slow).
    fn coded(ch: usize) -> &'static Coded {
        coded_at(DSD64, ch)
    }

    /// [`coded`] at DSD64, DSD128 or DSD256.
    fn coded_at(rate: u32, ch: usize) -> &'static Coded {
        static CACHE: [OnceLock<Coded>; 21] = [const { OnceLock::new() }; 21];
        let r = (rate / DSD64).trailing_zeros() as usize;
        CACHE[7 * r + ch].get_or_init(|| {
            let b = bits(rate, ch);
            let frames = (0..FRAMES).map(|k| crate::dst_enc::encode_frame(&frame_of(&b, k), 8)).collect();
            (b, frames)
        })
    }

    /// A DST DSDIFF file of `frames` (any bytes), with CRCs of `content` where given.
    fn write(p: &Path, rate: u32, ch: usize, frames: &[Vec<u8>], index: bool, content: Option<&[Vec<u8>]>) {
        let mut w = DstDffWriter::create(p, rate, ch, None).unwrap();
        for (k, f) in frames.iter().enumerate() {
            let c = content.map(|bits| crate::dst_enc::interleave(&frame_of(bits, k)));
            w.frame(f, c.as_deref()).unwrap();
        }
        w.finish(index).unwrap();
    }

    fn read_from(p: &Path, from: u64) -> Vec<Vec<u8>> {
        let h = probe_file(p).unwrap();
        let mut got = vec![Vec::new(); h.channels];
        crate::dsd::read_bitstream(p, &h, from, || true, |runs| {
            for (g, r) in got.iter_mut().zip(runs) {
                g.extend_from_slice(r);
            }
            true
        })
        .unwrap();
        got
    }

    #[test]
    fn dst_dff_decodes_to_the_exact_bits() {
        for (rate, ch) in [(DSD64, 1), (DSD64, 2), (DSD64, 6), (DSD128, 1), (DSD128, 2), (DSD128, 6), (4 * DSD64, 2)] {
            let fl = fl(rate);
            let (bits, frames) = coded_at(rate, ch);
            // Real coded frames, not plain ones passed through.
            assert!(frames.iter().all(|f| f[0] & 0x80 != 0 && f.len() < ch * fl), "{rate} Hz {ch} ch: frames not coded");
            for index in [false, true] {
                let p = tmp(&format!("exact-{rate}-{ch}-{index}.dff"));
                write(&p, rate, ch, frames, index, index.then_some(&bits[..]));
                let h = probe_file(&p).unwrap();
                assert_eq!((h.rate, h.channels, h.samples, h.container), (rate, ch, (FRAMES * fl * 8) as u64, "DFF"));
                let mut got = vec![Vec::new(); ch];
                read_runs(&p, |runs| {
                    for (g, r) in got.iter_mut().zip(runs) {
                        g.extend_from_slice(r);
                    }
                    true
                })
                .unwrap();
                assert!(got == *bits, "{rate} Hz {ch} ch, index {index}");
                // And the library lists it.
                assert!(crate::dsd::is_dsd_path(&p));
                let (info, _) = crate::library::scan_file(&p).unwrap();
                assert_eq!((info.format.as_str(), info.channels, info.sample_rate), ("DFF", ch, rate));
                assert!((info.duration - FRAMES as f64 / 75.0).abs() < 1e-9);
                std::fs::remove_file(&p).ok();
            }
        }
    }

    /// DoP and PCM tracks of a DST file are those of the same bits stored plain, from the start
    /// and from the middle.
    #[test]
    fn dst_dff_plays_like_plain_dff() {
        for (rate, ch) in [(DSD64, 2), (DSD64, 6), (DSD128, 2), (DSD128, 6)] {
            let (bits, frames) = coded_at(rate, ch);
            let plain = tmp(&format!("plain-{rate}-{ch}.dff"));
            write_dff(&plain, rate, bits).unwrap();
            let dst = tmp(&format!("dst-{rate}-{ch}.dff"));
            write(&dst, rate, ch, frames, false, None);
            let wait = |t: &std::sync::Arc<crate::decode::Track>| assert!(t.wait_for(usize::MAX, Duration::from_secs(30)));
            for start in [0.0, 0.07, 0.15] {
                let (a, b) = (open_dsd_at(&plain, DsdMode::Dop, start).unwrap(), open_dsd_at(&dst, DsdMode::Dop, start).unwrap());
                wait(&a);
                wait(&b);
                assert_eq!((b.frames(), b.held_from()), (a.frames(), a.held_from()), "{rate} Hz {ch} ch DoP from {start}");
                for f in a.held_from()..a.frames() {
                    for c in 0..ch {
                        assert_eq!(b.dop_payload(f, c), a.dop_payload(f, c), "{rate} Hz {ch} ch DoP from {start}: frame {f}");
                    }
                }
            }
            let (a, b) = (open_dsd(&plain, DsdMode::Pcm).unwrap(), open_dsd(&dst, DsdMode::Pcm).unwrap());
            wait(&a);
            wait(&b);
            assert_eq!(b.frames(), a.frames());
            for f in (0..a.frames()).step_by(7) {
                for c in 0..ch {
                    assert_eq!(b.sample(f, c), a.sample(f, c), "{rate} Hz {ch} ch PCM frame {f}");
                }
            }
            for p in [plain, dst] {
                std::fs::remove_file(p).ok();
            }
        }
    }

    /// A DST image with a CUE sheet plays as its tracks: each from its own DST frame (a CD
    /// frame is a DST frame), stereo and multichannel, with an index and without.
    #[test]
    fn a_dst_image_with_a_sheet_plays_as_its_tracks() {
        let base = tmp("cue");
        for (rate, ch, index) in [(DSD64, 2, false), (DSD64, 6, true), (DSD128, 2, true)] {
            let (_, frames) = coded_at(rate, ch);
            let dir = base.join(format!("{rate}-{ch}"));
            std::fs::create_dir_all(&dir).unwrap();
            let p = dir.join("Image.dff");
            write(&p, rate, ch, frames, index, None);
            crate::dsd::tests::plays_as_its_tracks(&p, &[0, 4, 9]);
        }
        let _ = std::fs::remove_dir_all(&base);
    }

    /// A seek finds its frame through the index (either reading of its offsets) or, when the
    /// index is missing or wrong, by walking the chunks.
    #[test]
    fn seeks_by_index_or_walk() {
        for rate in [DSD64, DSD128] {
            seeks_by_index_or_walk_at(rate);
        }
    }

    fn seeks_by_index_or_walk_at(rate: u32) {
        let fl = fl(rate);
        let (bits, frames) = coded_at(rate, 2);
        let p = tmp(&format!("seek-{rate}.dff"));
        write(&p, rate, 2, frames, true, Some(bits));
        let whole = std::fs::read(&p).unwrap();
        let dsti = whole.windows(4).rposition(|w| w == b"DSTI").unwrap() + 12;
        type Edit = Box<dyn Fn(&mut [u8])>;
        let variants: [(&str, Edit); 4] = [
            ("header offsets", Box::new(|_| {})),
            ("data offsets", Box::new(move |v| (0..FRAMES).for_each(|k| shift(v, dsti + 12 * k, 12)))),
            ("wrong index", Box::new(move |v| (0..FRAMES).for_each(|k| shift(v, dsti + 12 * k, 5)))),
            ("no index", Box::new(move |v| v[dsti - 12..dsti - 8].copy_from_slice(b"JUNK"))),
        ];
        let dst = whole.windows(4).position(|w| w == b"FRTE").unwrap() - 12;
        let first = dst + 12 + 18;
        for (i, (name, edit)) in variants.into_iter().enumerate() {
            let mut v = whole.clone();
            edit(&mut v);
            std::fs::write(&p, &v).unwrap();
            // The index is used where it is right, in either reading, and only there (the
            // renamed chunk still holds good entries; it is just not found as DSTI).
            let f = File::open(&p).unwrap();
            let size = u64::from_be_bytes(v[dst + 4..dst + 12].try_into().unwrap());
            let d = super::probe(&f, v.len() as u64, dst as u64 + 12, size, rate, 2, Some((dsti as u64, 12 * FRAMES as u64))).unwrap();
            let at = from_index(&mut Chunks::new(f, 0).unwrap(), &d, 1);
            let want = (first + 12 + frames[0].len() + frames[0].len() % 2 + 16) as u64;
            assert_eq!(at, (i != 2).then_some(want), "{rate} Hz {name}");
            for k in [1usize, 6, 14] {
                for extra in [0, 1000] {
                    let from = (k * fl + extra) as u64;
                    let got = read_from(&p, from);
                    for c in 0..2 {
                        assert!(got[c] == bits[c][from as usize..], "{rate} Hz {name}: from frame {k} + {extra}, channel {c}");
                    }
                }
            }
        }
        // Past the end: nothing, no error.
        assert!(read_from(&p, (FRAMES * fl) as u64).iter().all(|c| c.is_empty()));
        std::fs::remove_file(&p).ok();
    }

    /// A walk in one file doesn't hold up a seek in another.
    #[test]
    fn a_walk_holds_up_only_its_own_file() {
        let (bits, frames) = coded(2);
        let (a, b) = (tmp("walk-a.dff"), tmp("walk-b.dff"));
        for p in [&a, &b] {
            write(p, DSD64, 2, frames, false, None);
        }
        let d = |p: &Path| {
            let v = std::fs::read(p).unwrap();
            let dst = v.windows(4).position(|w| w == b"FRTE").unwrap() - 12;
            let size = u64::from_be_bytes(v[dst + 4..dst + 12].try_into().unwrap());
            super::probe(&File::open(p).unwrap(), v.len() as u64, dst as u64 + 12, size, DSD64, 2, None).unwrap()
        };
        let (da, db) = (d(&a), d(&b));
        let held = walk_of(&a, &da).unwrap();
        let busy = held.lock().unwrap();
        let (tx, rx) = std::sync::mpsc::channel();
        let other = b.clone();
        std::thread::spawn(move || tx.send(from_walk(&other, &db, 6).unwrap()).unwrap());
        let at = rx.recv_timeout(Duration::from_secs(10)).expect("waited for another file's walk");
        assert!(at.is_some());
        drop(busy);
        assert!(from_walk(&a, &da, 6).unwrap().is_some());
        assert!(read_from(&a, 6 * FL as u64)[0] == bits[0][6 * FL..]);
        for p in [a, b] {
            std::fs::remove_file(p).ok();
        }
    }

    /// DSDIFF channel IDs place the speakers of a DST file too.
    #[test]
    fn dst_dff_channel_ids_place_the_speakers() {
        use crate::channels::Speaker::*;
        let (_, frames) = coded(6);
        let p = tmp("ids.dff");
        let order = [FrontCenter, FrontLeft, FrontRight, BackLeft, BackRight, Lfe];
        let mut w = DstDffWriter::create(&p, DSD64, 6, Some(&order)).unwrap();
        for f in frames {
            w.frame(f, None).unwrap();
        }
        w.finish(false).unwrap();
        assert_eq!(probe_file(&p).unwrap().speakers.as_deref(), Some(&order[..]));
        let t = open_dsd(&p, DsdMode::Dop).unwrap();
        assert_eq!(t.layout, order);
        assert!(t.wait_for(usize::MAX, Duration::from_secs(30)));
        std::fs::remove_file(&p).ok();
    }

    fn shift(v: &mut [u8], at: usize, by: u64) {
        let o = u64::from_be_bytes(v[at..at + 8].try_into().unwrap()) + by;
        v[at..at + 8].copy_from_slice(&o.to_be_bytes());
    }

    #[test]
    fn a_cut_off_file_plays_its_whole_frames() {
        let (bits, frames) = coded(2);
        let p = tmp("cut.dff");
        write(&p, DSD64, 2, frames, false, None);
        let v = std::fs::read(&p).unwrap();
        // Cut in the middle of frame 7.
        let at = v.windows(4).enumerate().filter(|(_, w)| *w == b"DSTF").nth(7).unwrap().0 + 40;
        std::fs::write(&p, &v[..at]).unwrap();
        let h = probe_file(&p).unwrap();
        assert_eq!(h.samples, (7 * FL * 8) as u64);
        let got = read_from(&p, 0);
        assert!(got[0] == bits[0][..7 * FL] && got[1] == bits[1][..7 * FL]);
        // A seek into what is missing plays nothing.
        assert!(read_from(&p, (10 * FL) as u64)[0].is_empty());

        // A whole file whose FRTE claims 2^32 − 1 frames: no more than the chunk can hold,
        // and playback ends with the frames there are.
        let mut v = v.clone();
        let frte = v.windows(4).position(|w| w == b"FRTE").unwrap() + 12;
        v[frte..frte + 4].copy_from_slice(&u32::MAX.to_be_bytes());
        std::fs::write(&p, &v).unwrap();
        let h = probe_file(&p).unwrap();
        assert!(h.samples / 8 <= v.len() as u64 / MIN_UNIT * FL as u64, "samples {}", h.samples);
        assert!(read_from(&p, 0) == *bits);
        std::fs::remove_file(&p).ok();
    }

    #[test]
    fn damaged_frames_play_as_silence_or_end_the_track() {
        let (bits, frames) = coded(2);
        let p = tmp("damaged.dff");
        let mut frames = frames.clone();
        frames[3] = vec![0x80]; // too short to be a frame
        frames[5] = vec![0xA5; 70_000]; // longer than any frame: skipped, never read
        frames[9][1..].iter_mut().step_by(3).for_each(|b| *b ^= 0x5A); // garbled code
        write(&p, DSD64, 2, &frames, false, None);
        let got = read_from(&p, 0);
        for c in 0..2 {
            assert_eq!(got[c].len(), FRAMES * FL);
            for k in 0..FRAMES {
                let (g, w) = (&got[c][k * FL..(k + 1) * FL], &bits[c][k * FL..(k + 1) * FL]);
                match k {
                    3 | 5 => assert!(g.iter().all(|&b| b == SILENCE), "frame {k}"),
                    // Garbled code either fails a rule (silence) or decodes to other bits.
                    9 => {}
                    _ => assert!(g == w, "frame {k}"),
                }
            }
        }
        // A forged size on frame 8's chunk: the walk can't go on, so the track ends there.
        let mut v = std::fs::read(&p).unwrap();
        let f8 = v.windows(4).enumerate().filter(|(_, w)| *w == b"DSTF").nth(8).unwrap().0;
        v[f8 + 4..f8 + 12].copy_from_slice(&(u64::MAX - 3).to_be_bytes());
        std::fs::write(&p, &v).unwrap();
        let got = read_from(&p, 0);
        assert!(got[0].len() == 8 * FL && got[0][..3 * FL] == bits[0][..3 * FL]);
        std::fs::remove_file(&p).ok();
    }

    /// DST frames are 1/75 s at DSD64 to DSD512, of 1 to 6 channels.
    #[test]
    fn rates_and_channels_dst_has() {
        assert_eq!([DSD64, DSD128, 4 * DSD64, 8 * DSD64].map(frame_bytes), [4704, 9408, 18_816, 37_632].map(Some));
        assert_eq!([DSD64 / 2, 3 * DSD64, 16 * DSD64, 64 * 48_000, 128 * 48_000].map(frame_bytes), [None; 5]);
        let (_, frames) = coded(2);
        let p = tmp("rates.dff");
        // The header alone says how long the frames are (these are DSD64's, never decoded).
        write(&p, 8 * DSD64, 2, frames, false, None);
        let h = probe_file(&p).unwrap();
        assert_eq!((h.rate, h.samples), (8 * DSD64, (FRAMES * 8 * FL * 8) as u64));
        for rate in [3 * DSD64, 16 * DSD64, 64 * 48_000] {
            write(&p, rate, 2, frames, false, None);
            let e = probe_file(&p).unwrap_err().to_string();
            assert!(e.contains("DST frames exist for DSD64 to DSD512 of the 44.1 kHz family"), "{e}");
        }
        write(&p, DSD64, 8, frames, false, None);
        let e = probe_file(&p).unwrap_err().to_string();
        assert!(e.contains("8 channels"), "{e}");
        std::fs::remove_file(&p).ok();
    }

    /// Decode speed, in frames per second (75 is real time) and as a multiple of real time:
    /// the decoder alone (one frame at a time, then `lanes` in lockstep), the reader (file,
    /// thread and all), and whole PCM tracks against the same bits stored plain. On generated
    /// music-like 2- and 6-channel frames of DSD64 and DSD128 coded with 128-tap filters (the
    /// most DST has, so the slowest to decode), or on $BITSPRING_DST_DFF. Ignored by default:
    /// `cargo test --release -p hifi-engine --lib dsdiff_dst::tests::speed -- --ignored --nocapture`.
    #[test]
    #[ignore]
    fn speed() {
        const N: usize = 300; // 4 s
        let files: Vec<(PathBuf, Option<PathBuf>)> = match std::env::var("BITSPRING_DST_DFF") {
            Ok(p) => vec![(PathBuf::from(p), None)],
            Err(_) => [(DSD64, 2usize), (DSD64, 6), (DSD128, 2), (DSD128, 6)]
                .into_iter()
                .map(|(rate, ch)| {
                    let signal = crate::dst_enc::sdm_frames(7 + ch as u64, ch, N, fl(rate));
                    let mut frames = vec![Vec::new(); N];
                    let per = N.div_ceil(std::thread::available_parallelism().map_or(4, |n| n.get()));
                    std::thread::scope(|s| {
                        for (sig, out) in signal.chunks(per).zip(frames.chunks_mut(per)) {
                            s.spawn(move || sig.iter().zip(out).for_each(|(sig, o)| *o = crate::dst_enc::encode_frame(sig, 128)));
                        }
                    });
                    let bits: Vec<Vec<u8>> = (0..ch).map(|c| signal.iter().flat_map(|f| f[c].clone()).collect()).collect();
                    let (dst, plain) = (tmp(&format!("speed-{rate}-{ch}.dff")), tmp(&format!("speed-{rate}-{ch}-plain.dff")));
                    write(&dst, rate, ch, &frames, true, None);
                    write_dff(&plain, rate, &bits).unwrap();
                    (dst, Some(plain))
                })
                .collect(),
        };
        for (dst, plain) in files {
            let h = probe_file(&dst).unwrap();
            let (ch, fl) = (h.channels, fl(h.rate));
            // The frames, read once.
            let v = std::fs::read(&dst).unwrap();
            let mut frames: Vec<&[u8]> = Vec::new();
            let mut at = v.windows(4).position(|w| w == b"FRTE").unwrap() - 12 + 12;
            while at + 12 <= v.len() {
                let size = u64::from_be_bytes(v[at + 4..at + 12].try_into().unwrap()) as usize;
                if &v[at..at + 4] == b"DSTF" {
                    frames.push(&v[at + 12..at + 12 + size]);
                } else if &v[at..at + 4] == b"DSTI" {
                    break;
                }
                at += 12 + size + size % 2;
            }
            let n = frames.len();
            let coded: usize = frames.iter().map(|f| f.len()).sum();
            eprintln!("{}: {}, {ch} ch, {n} frames, {:.0} % of plain", dst.display(), dsd_name(h.rate), 100.0 * coded as f64 / (n * ch * fl) as f64);
            let rate = |what: &str, secs: f64| eprintln!("  {what:<28} {:>6.0} frames/s  {:>5.1}× real time", n as f64 / secs, n as f64 / 75.0 / secs);
            let mut dec = DstDecoder::new(fl);
            let mut out = vec![0u8; ch * fl];
            let t = std::time::Instant::now();
            for f in &frames {
                dec.decode(f, ch as u8, &mut out).unwrap();
            }
            rate("decoder, 1 frame at a time", t.elapsed().as_secs_f64());
            let lanes = crate::dst_dec::lanes(ch as u8);
            let mut outs = vec![vec![0u8; ch * fl]; lanes];
            let t = std::time::Instant::now();
            for group in frames.chunks(lanes) {
                let mut o: Vec<&mut [u8]> = outs.iter_mut().map(|v| v.as_mut_slice()).collect();
                assert!(dec.decode_many(group, ch as u8, &mut o).iter().all(|r| r.is_ok()));
            }
            rate(&format!("decoder, {lanes} in lockstep"), t.elapsed().as_secs_f64());
            let t = std::time::Instant::now();
            let got = read_from(&dst, 0);
            rate("reader (file, thread)", t.elapsed().as_secs_f64());
            assert_eq!(got[0].len(), n * fl);
            for (name, p) in [("PCM track, DST", Some(&dst)), ("PCM track, plain DFF", plain.as_ref())] {
                let Some(p) = p else { continue };
                let t = std::time::Instant::now();
                let track = open_dsd(p, DsdMode::Pcm).unwrap();
                assert!(track.wait_for(usize::MAX, Duration::from_secs(600)));
                rate(name, t.elapsed().as_secs_f64());
            }
            if plain.is_some() {
                std::fs::remove_file(&dst).ok();
            }
            if let Some(p) = plain {
                std::fs::remove_file(p).ok();
            }
        }
    }

    /// Every frame of $BITSPRING_DST_DFF decodes, and to its `DSTC` CRC where it has one;
    /// counts them. Ignored by default:
    /// `BITSPRING_DST_DFF=file.dff cargo test --release -p hifi-engine --lib dsdiff_dst::tests::every_frame -- --ignored --nocapture`.
    #[test]
    #[ignore]
    fn every_frame_decodes_to_its_crc() {
        let p = PathBuf::from(std::env::var("BITSPRING_DST_DFF").expect("BITSPRING_DST_DFF"));
        let h = probe_file(&p).unwrap();
        let v = std::fs::read(&p).unwrap();
        // The DST chunk: the one FRTE opens.
        let dst = v.windows(4).position(|w| w == b"FRTE").expect("not DST") - 12;
        let size = u64::from_be_bytes(v[dst + 4..dst + 12].try_into().unwrap());
        let d = super::probe(&File::open(&p).unwrap(), v.len() as u64, dst as u64 + 12, size, h.rate, h.channels, None).unwrap();
        assert_eq!(h.samples, d.frames * d.frame_bytes * 8);
        let mut dec = DstDecoder::new(d.frame_bytes as usize);
        let mut out = vec![0u8; d.channels * d.frame_bytes as usize];
        let (mut frames, mut crcs, mut bad, mut wrong) = (0u64, 0u64, 0u64, 0u64);
        let mut decoded = false;
        // Frames kept to check seeks against: (number, interleaved bits).
        let mut ks: Vec<u64> = [1, d.frames / 3, d.frames.saturating_sub(1)].into_iter().filter(|&k| k < d.frames).collect();
        ks.dedup();
        let mut picks: Vec<(u64, Vec<u8>)> = ks.into_iter().map(|k| (k, Vec::new())).collect();
        let mut at = d.start as usize;
        let t = std::time::Instant::now();
        while at + 12 <= d.end as usize {
            let size = u64::from_be_bytes(v[at + 4..at + 12].try_into().unwrap()) as usize;
            let body = &v[at + 12..(at + 12 + size).min(v.len())];
            match &v[at..at + 4] {
                b"DSTF" => {
                    decoded = dec.decode(body, d.channels as u8, &mut out).is_ok();
                    bad += u64::from(!decoded);
                    if let Some((_, o)) = picks.iter_mut().find(|(k, _)| *k == frames) {
                        *o = out.clone();
                    }
                    frames += 1;
                }
                b"DSTC" if size == 4 && decoded => {
                    crcs += 1;
                    wrong += u64::from(crc(&out) != u32::from_be_bytes(body.try_into().unwrap()));
                }
                _ => {}
            }
            at += 12 + size + size % 2;
        }
        let secs = t.elapsed().as_secs_f64();
        eprintln!(
            "{}: {}, {} ch, {:.2} s; {frames} frames (FRTE {}), {bad} not decoded, {crcs} CRCs, {wrong} wrong; {:.0} frames/s",
            p.display(),
            dsd_name(h.rate),
            d.channels,
            h.samples as f64 / h.rate as f64,
            d.frames,
            frames as f64 / secs,
        );
        assert_eq!((frames, bad, wrong), (d.frames, 0, 0));
        // A seek into a frame (through the index if the file has one) plays from there on.
        let fl = d.frame_bytes as usize;
        for (k, want) in &picks {
            let from = k * d.frame_bytes + 100;
            let mut first: Option<Vec<Vec<u8>>> = None;
            crate::dsd::read_bitstream(&p, &h, from, || true, |runs| {
                first = Some(runs.to_vec());
                false
            })
            .unwrap();
            let first = first.expect("nothing read");
            for (c, run) in first.iter().enumerate() {
                let want: Vec<u8> = want.iter().skip(c).step_by(d.channels).skip(100).copied().collect();
                assert!(run.len() >= fl - 100 && run[..fl - 100] == want[..], "seek to frame {k}, channel {c}");
            }
        }
    }

    /// The test vectors of DSDIFF 1.5, 8.4.6.1.
    #[test]
    fn frame_crc() {
        assert_eq!(crc(&[0x69; 4704]), 0x2159_B5D9);
        assert_eq!(crc(&[0x69; 9408]), 0x2B3A_B9F8);
        assert_eq!(crc(&[0x55; 9408]), 0x380C_A058);
    }
}
