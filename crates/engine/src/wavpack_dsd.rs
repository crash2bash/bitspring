//! DSD in WavPack files (.wv). WavPack 5 packs DSF and DSDIFF audio losslessly: every block
//! carries the DSD flag, and its audio sits in one ID_DSD_BLOCK sub-block, either stored as is
//! or compressed by one of two coders ("fast", a byte-wise range coder over probability
//! tables, and "high", a bit-wise one driven by an adaptive filter). Bytes come out MSB first
//! (the oldest bit on top, as DSDIFF has them), which is what the DSD path takes.
//!
//! The decoders are a port of the reference decoder, WavPack's `src/unpack_dsd.c`, with the
//! block and sub-block parsing of `src/open_utils.c` and `src/unpack_utils.c`. Its licence:
//!
//! ```text
//!                   Copyright (c) 1998 - 2025 David Bryant
//!                           All rights reserved.
//!
//! Redistribution and use in source and binary forms, with or without
//! modification, are permitted provided that the following conditions are met:
//!
//!     * Redistributions of source code must retain the above copyright notice,
//!       this list of conditions and the following disclaimer.
//!     * Redistributions in binary form must reproduce the above copyright notice,
//!       this list of conditions and the following disclaimer in the
//!       documentation and/or other materials provided with the distribution.
//!     * Neither the name of the copyright holder nor the names of its
//!       contributors may be used to endorse or promote products derived from
//!       this software without specific prior written permission.
//!
//! THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
//! AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
//! IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
//! ARE DISCLAIMED. IN NO EVENT SHALL THE REGENTS OR CONTRIBUTORS BE LIABLE FOR
//! ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
//! DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
//! SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
//! CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
//! OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
//! OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
//! ```
//!
//! A WavPack "sample" of a DSD file is one byte per channel, so block indexes and lengths
//! count bytes per channel. Each block decodes on its own (the coders start afresh), which
//! makes seeking a walk over the block headers.

use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;

use anyhow::{Context, Result, anyhow, bail};

use crate::decode::TrackMeta;

/// Bytes per channel `read_bitstream` can start at (any multiple works; this one keeps the
/// PCM converter's warm-up block as long as the DSDIFF one).
pub const STEP: u64 = 4096;

const HEADER: usize = 32;

// Block header flags (include/wavpack.h).
const MONO_FLAG: u32 = 4;
const HYBRID_FLAG: u32 = 8;
const INITIAL_BLOCK: u32 = 0x800;
const FINAL_BLOCK: u32 = 0x1000;
const SRATE_LSB: u32 = 23;
const SRATE_MASK: u32 = 0xf << SRATE_LSB;
const HAS_CHECKSUM: u32 = 0x1000_0000;
const FALSE_STEREO: u32 = 0x4000_0000;
const MONO_DATA: u32 = MONO_FLAG | FALSE_STEREO;
const DSD_FLAG: u32 = 0x8000_0000;

// Sub-block ids.
const ID_OPTIONAL_DATA: u8 = 0x20;
const ID_ODD_SIZE: u8 = 0x40;
const ID_LARGE: u8 = 0x80;
const ID_DUMMY: u8 = 0x0;
const ID_CHANNEL_INFO: u8 = 0xd;
const ID_DSD_BLOCK: u8 = 0xe;
const ID_SAMPLE_RATE: u8 = ID_OPTIONAL_DATA | 0x7;
const ID_BLOCK_CHECKSUM: u8 = ID_OPTIONAL_DATA | 0xf;

const SAMPLE_RATES: [u32; 15] = [6000, 8000, 9600, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000, 64000, 88200, 96000, 192000];

/// "fast" mode limits (src/wavpack_local.h).
const MAX_HISTORY_BITS: u8 = 5;
const MAX_BYTES_PER_BIN: usize = 1280;

/// A block holds fewer samples than this (`read_next_header`: the top bytes of block_samples
/// below 3 and 0), so a block never decodes to more than 2 × 196607 bytes.
const MAX_BLOCK_SAMPLES: u32 = 0x30000;

/// How far past junk the reference looks for the next block.
const MAX_SKIP: u64 = 1 << 20;
/// Most channels we play (as for DSF and DSDIFF).
const MAX_CHANNELS: usize = 8;
/// What a damaged block plays as instead: DSD silence.
const SILENCE: u8 = 0x69;

#[derive(Debug, Clone, Copy)]
pub(crate) struct Header {
    /// The whole block, header included.
    len: u64,
    pub(crate) index: u64,
    /// None: unknown.
    pub(crate) total: Option<u64>,
    /// 0: a block without audio.
    pub(crate) samples: u32,
    flags: u32,
    crc: u32,
}

fn le32(b: &[u8]) -> u32 {
    u32::from_le_bytes(b[..4].try_into().unwrap())
}

/// A block header, if these 32 bytes are a plausible one (the reference's test in
/// `read_next_header`: even size from 24 bytes to 1 MB, stream version 0x402–0x410, fewer
/// than 196608 samples).
fn parse_header(b: &[u8]) -> Option<Header> {
    if b.len() < HEADER || &b[..4] != b"wvpk" {
        return None;
    }
    let size = le32(&b[4..]);
    let ok = size & 1 == 0
        && (24..1 << 20).contains(&size)
        && b[9] == 4
        && (2..=0x10).contains(&b[8])
        && le32(&b[20..]) < MAX_BLOCK_SAMPLES;
    if !ok {
        return None;
    }
    let total32 = le32(&b[12..]);
    let total = (total32 != u32::MAX).then(|| (total32 as u64 + ((b[11] as u64) << 32)).saturating_sub(b[11] as u64));
    Some(Header {
        len: size as u64 + 8,
        index: le32(&b[16..]) as u64 + ((b[10] as u64) << 32),
        total,
        samples: le32(&b[20..]),
        flags: le32(&b[24..]),
        crc: le32(&b[28..]),
    })
}

/// The file, read block by block (PCM's too, see [`crate::lossless`]).
pub(crate) struct Blocks {
    f: File,
    /// Where the part read ends (the file's end).
    len: u64,
    pub(crate) pos: u64,
    /// How far past junk the next block is looked for.
    reach: u64,
}

impl Blocks {
    fn open(path: &Path) -> Result<Self> {
        let f = File::open(path).with_context(|| format!("open {}", path.display()))?;
        let len = f.metadata()?.len();
        Ok(Self::within(f, 0..len, MAX_SKIP))
    }

    /// The blocks in `part` of the file, the next one looked for up to `reach` bytes past junk.
    pub(crate) fn within(f: File, part: std::ops::Range<u64>, reach: u64) -> Self {
        Self { f, len: part.end, pos: part.start, reach }
    }

    /// The next block header from `pos` on (skipping junk as far as `reach`), with its offset.
    pub(crate) fn next_header(&mut self) -> Result<Option<(u64, Header)>> {
        let mut at = self.pos;
        let mut head = [0u8; HEADER];
        if at + HEADER as u64 <= self.len {
            self.f.seek(SeekFrom::Start(at))?;
            self.f.read_exact(&mut head)?;
            if let Some(h) = parse_header(&head) {
                return Ok(Some((at, h)));
            }
        }
        // Not at a block: look further (tags at the end, or damage).
        let mut buf = vec![0u8; 64 << 10];
        at += 1;
        while at + HEADER as u64 <= self.len && at - self.pos <= self.reach {
            let n = (buf.len() as u64).min(self.len - at) as usize;
            self.f.seek(SeekFrom::Start(at))?;
            self.f.read_exact(&mut buf[..n])?;
            for i in 0..=n - HEADER {
                if buf[i] == b'w'
                    && let Some(h) = parse_header(&buf[i..i + HEADER])
                {
                    return Ok(Some((at + i as u64, h)));
                }
            }
            at += (n - HEADER + 1) as u64;
        }
        Ok(None)
    }

    /// The next whole block (header included), or None at the end. A block cut short by the
    /// end of the file ends it too.
    pub(crate) fn next_block(&mut self, buf: &mut Vec<u8>) -> Result<Option<Header>> {
        let Some((at, h)) = self.next_header()? else { return Ok(None) };
        if at + h.len > self.len {
            return Ok(None);
        }
        buf.resize(h.len as usize, 0);
        self.f.seek(SeekFrom::Start(at))?;
        self.f.read_exact(buf)?;
        self.pos = at + h.len;
        Ok(Some(h))
    }

    /// Step over the block whose header `next_header` just returned at `at`.
    pub(crate) fn skip(&mut self, at: u64, h: &Header) {
        self.pos = at + h.len;
    }

    /// The sample after the last one of the whole blocks from `pos` on (their headers walked to
    /// the end), those before sample `initial` left out: how long a file is that doesn't say.
    pub(crate) fn walk_to_end(&mut self, initial: u64) -> Result<u64> {
        let mut end = initial;
        while let Some((at, h)) = self.next_header()?.filter(|(at, h)| at + h.len <= self.len) {
            if h.samples > 0 && h.index >= initial {
                end = end.max(h.index + h.samples as u64);
            }
            self.skip(at, &h);
        }
        Ok(end)
    }

    /// The block (a multichannel group's first) holding sample `target`, or the last one before
    /// it: its first sample, `pos` left at it. None: there is none.
    pub(crate) fn find(&mut self, target: u64) -> Result<Option<u64>> {
        // The headers walked from a group not far before it. (Tried here and there in the file,
        // the search doesn't go far past junk: a long tail would be read over and over. The
        // walk then does.)
        let reach = std::mem::replace(&mut self.reach, MAX_SKIP);
        let near = near(self, target);
        self.reach = reach;
        self.pos = near?;
        let mut start = None;
        while let Some((at, h)) = self.next_header()? {
            if h.samples > 0 && h.flags & INITIAL_BLOCK != 0 {
                if h.index > target {
                    break;
                }
                start = Some((at, h.index));
                if target < h.index + h.samples as u64 {
                    break;
                }
            }
            self.skip(at, &h);
        }
        Ok(start.map(|(at, index)| {
            self.pos = at;
            index
        }))
    }
}

/// The sub-blocks of a block: (id without the size bits, data). Stops at the first one that
/// doesn't fit; `exact` tells whether they filled the block to the byte.
fn sub_blocks(block: &[u8]) -> (Vec<(u8, std::ops::Range<usize>)>, bool) {
    let mut out = Vec::new();
    let mut p = HEADER;
    let end = block.len();
    while end - p >= 2 {
        let mut id = block[p];
        let mut len = (block[p + 1] as usize) << 1;
        p += 2;
        if id & ID_LARGE != 0 {
            if end - p < 2 {
                return (out, false);
            }
            len += ((block[p] as usize) << 9) + ((block[p + 1] as usize) << 17);
            p += 2;
            id &= !ID_LARGE;
        }
        // Padded to an even length: the stored size counts the pad byte.
        let padded = len;
        if id & ID_ODD_SIZE != 0 {
            if len == 0 {
                return (out, false);
            }
            id &= !ID_ODD_SIZE;
            len -= 1;
        }
        if end - p < padded {
            return (out, false);
        }
        out.push((id, p..p + len));
        p += padded;
    }
    (out, p == end)
}

/// The block's own checksum, where it has one (`WavpackVerifySingleBlock`): a 16- or 32-bit
/// sum over the 16-bit words in front of the checksum sub-block.
fn checksum_ok(block: &[u8], flags: u32) -> bool {
    let (subs, exact) = sub_blocks(block);
    if !exact {
        return false;
    }
    let mut passed = false;
    for (id, r) in &subs {
        if *id != ID_BLOCK_CHECKSUM {
            continue;
        }
        // The sub-block's own two header bytes are not summed.
        let sum = word_sum(&block[..r.start - 2]);
        let d = &block[r.clone()];
        let ok = match d.len() {
            4 => le32(d) == sum,
            2 => {
                let s = sum ^ (sum >> 16);
                d[0] == s as u8 && d[1] == (s >> 8) as u8
            }
            _ => false,
        };
        if !ok {
            return false;
        }
        passed = true;
    }
    passed || flags & HAS_CHECKSUM == 0
}

/// The block checksum's sum: 16-bit little-endian words, each added to three times the sum
/// before.
fn word_sum(bytes: &[u8]) -> u32 {
    bytes.as_chunks::<2>().0.iter().fold(u32::MAX, |s, w| s.wrapping_mul(3).wrapping_add(u16::from_le_bytes(*w) as u32))
}

/// What the first audio block says about the whole file.
struct Format {
    channels: usize,
    /// 1-bit samples per second.
    rate: u32,
    /// The speakers the channels are for, in stored order: the file's channel mask (WAVE's
    /// bits) when it places every channel, else None (the usual layout for the count).
    speakers: Option<Vec<crate::channels::Speaker>>,
}

/// ID_CHANNEL_INFO (`read_channel_info` in `src/open_utils.c`): the channel count and the
/// channel mask. Up to 5 bytes: the count, then the mask's bytes, lowest first. 6 or 7 (the
/// layout for more than 255 channels): the count less one in byte 0 and the low nibble of
/// byte 2, the stream count in between, then 3 or 4 mask bytes.
fn channel_info(d: &[u8]) -> (usize, u32) {
    let (channels, mask) = if d.len() >= 6 { ((d[0] as usize | ((d[2] as usize & 0xf) << 8)) + 1, &d[3..]) } else { (d[0] as usize, &d[1..]) };
    (channels, mask.iter().rev().fold(0, |m, &b| m << 8 | b as u32))
}

/// The speakers a channel mask names, when it names one for each of `channels` (as a WAVE or
/// FLAC file's mask is taken; see `decode.rs`). A mask with fewer leaves the rest unplaced,
/// and with more is one the reference refuses: either way, the count decides.
fn speakers(mask: u32, channels: usize) -> Option<Vec<crate::channels::Speaker>> {
    (mask.count_ones() as usize == channels).then(|| crate::channels::from_mask(mask as u64))
}

fn format_of(block: &[u8], h: &Header) -> Result<Format> {
    if h.flags & DSD_FLAG == 0 {
        bail!("WavPack: not DSD");
    }
    let mut channels = if h.flags & MONO_FLAG != 0 { 1 } else { 2 };
    let mut mask = 0;
    let srate = (h.flags & SRATE_MASK) >> SRATE_LSB;
    let mut rate = SAMPLE_RATES.get(srate as usize).copied().unwrap_or(44_100);
    let mut shift = None;
    for (id, r) in sub_blocks(block).0 {
        let d = &block[r];
        match id {
            ID_CHANNEL_INFO if !d.is_empty() && d.len() <= 7 => {
                (channels, mask) = channel_info(d);
            }
            ID_SAMPLE_RATE if d.len() == 3 || d.len() == 4 => {
                rate = d[0] as u32 | (d[1] as u32) << 8 | (d[2] as u32) << 16 | if d.len() == 4 { (d[3] as u32 & 0x7f) << 24 } else { 0 };
            }
            ID_DSD_BLOCK if !d.is_empty() => shift = Some(d[0]),
            _ => {}
        }
    }
    let shift = shift.ok_or_else(|| anyhow!("WavPack DSD: first block has no DSD data"))?;
    // Stored rate × 2^shift = bytes per second; × 8 = bits.
    let bits = (shift <= 31).then(|| (rate as u64) << shift << 3).filter(|r| (crate::dsd::DSD64 as u64 / 2..=crate::dsd::MAX_DSD_RATE as u64).contains(r));
    let Some(bits) = bits else { bail!("WavPack DSD: implausible rate ({rate} Hz × 2^{shift})") };
    if !(1..=MAX_CHANNELS).contains(&channels) {
        bail!("WavPack DSD: {channels} channels");
    }
    Ok(Format { channels, rate: bits as u32, speakers: speakers(mask, channels) })
}

/// The first block that carries audio (the reference allows 16 others before it).
fn first_audio(b: &mut Blocks, buf: &mut Vec<u8>) -> Result<Header> {
    for _ in 0..=16 {
        match b.next_block(buf)? {
            Some(h) if h.samples > 0 => return Ok(h),
            Some(_) => {}
            None => break,
        }
    }
    bail!("WavPack: no audio")
}

/// A .wv file whose audio is DSD (reads the first block header or two).
pub fn is_dsd(path: &Path) -> bool {
    if !path.extension().and_then(|e| e.to_str()).is_some_and(|e| e.eq_ignore_ascii_case("wv")) {
        return false;
    }
    let Ok(mut b) = Blocks::open(path) else { return false };
    for _ in 0..=16 {
        match b.next_header() {
            Ok(Some((at, h))) if h.samples == 0 => b.skip(at, &h),
            Ok(Some((_, h))) => return h.flags & DSD_FLAG != 0,
            _ => return false,
        }
    }
    false
}

/// What a file holds, for the DSD path.
pub struct Head {
    pub rate: u32,
    pub channels: usize,
    /// Where the file says its channels go (its channel mask); None: the usual layout for
    /// the count.
    pub speakers: Option<Vec<crate::channels::Speaker>>,
    /// 1-bit samples per channel.
    pub samples: u64,
    pub meta: TrackMeta,
}

pub fn probe(path: &Path) -> Result<Head> {
    let mut b = Blocks::open(path)?;
    let mut buf = Vec::new();
    let h = first_audio(&mut b, &mut buf)?;
    let f = format_of(&buf, &h)?;
    let total = match h.total.filter(|_| h.index == 0) {
        Some(t) => t,
        // Unknown (or a file cut from a longer one): where the last block ends.
        None => {
            (h.index + h.samples as u64).max(b.walk_to_end(h.index)?) - h.index
        }
    };
    // Never trust the header beyond what the file could hold: every block takes 32 bytes
    // at least and holds fewer than 196608 bytes per channel.
    let total = total.min((b.len / HEADER as u64 + 1) * MAX_BLOCK_SAMPLES as u64);
    let mut meta = crate::lossless::read_tags(path).unwrap_or_default();
    if meta.cover.is_none() {
        meta.cover = crate::decode::folder_cover(path);
    }
    Ok(Head { rate: f.rate, channels: f.channels, speakers: f.speakers, samples: total * 8, meta })
}

/// Read the DSD from byte `from` of each channel on, as per-channel runs (MSB = oldest bit).
/// `sink` returns false to stop. A damaged block plays as silence (the reference mutes it
/// too); a coder this port doesn't know is an error.
pub fn read_bitstream(path: &Path, from: u64, mut sink: impl FnMut(&[Vec<u8>]) -> bool) -> Result<()> {
    let mut b = Blocks::open(path)?;
    let mut buf = Vec::new();
    let first = first_audio(&mut b, &mut buf)?;
    let f = format_of(&buf, &first)?;
    let initial = first.index;
    let total = probe_total(&first);
    // The block group holding byte `from`.
    let target = initial + from;
    let Some(index) = b.find(target)? else { return Ok(()) };
    let mut skip = target.saturating_sub(index) as usize;
    let mut left = total.map(|t| t.saturating_sub(from));
    let mut out: Vec<Vec<u8>> = vec![Vec::new(); f.channels];
    let mut dec = Decoder::default();
    while left != Some(0) {
        if !next_group(&mut b, &mut buf, &mut dec, f.channels, &mut out)? {
            break;
        }
        let have = out[0].len();
        let s = skip.min(have);
        skip -= s;
        let mut n = have - s;
        if let Some(l) = &mut left {
            n = n.min(*l as usize);
            *l -= n as u64;
        }
        if s > 0 || n < have - s {
            for o in &mut out {
                o.truncate(s + n);
                o.drain(..s);
            }
        }
        if n > 0 && !sink(&out) {
            break;
        }
    }
    Ok(())
}

/// An offset at or before the group holding sample `target`, close to it: the file bisected on
/// the first group found after a byte offset (searched for, as after damage). So a seek in a
/// long file reads a few dozen blocks, not every header, which on a slow card is the whole file.
fn near(b: &mut Blocks, target: u64) -> Result<u64> {
    let (mut lo, mut hi) = (0u64, b.len);
    while hi - lo > 1 << 18 {
        let mid = lo + (hi - lo) / 2;
        b.pos = mid;
        let mut found = None;
        // Past the other streams' blocks of a multichannel group.
        for _ in 0..64 {
            let Some((at, h)) = b.next_header()? else { break };
            if h.samples > 0 && h.flags & INITIAL_BLOCK != 0 {
                found = Some((at, h.index));
                break;
            }
            b.skip(at, &h);
        }
        match found {
            Some((at, index)) if index <= target && at < hi => lo = at,
            _ => hi = mid,
        }
    }
    Ok(lo)
}

fn probe_total(first: &Header) -> Option<u64> {
    first.total.filter(|_| first.index == 0)
}

/// Decode the next group of blocks (one per stream, all for the same stretch) into `out`, one
/// run per channel. False at the end of the file.
fn next_group(b: &mut Blocks, buf: &mut Vec<u8>, dec: &mut Decoder, channels: usize, out: &mut [Vec<u8>]) -> Result<bool> {
    let mut group: Option<(u64, u32)> = None;
    let mut at = 0;
    while let Some(h) = b.next_block(buf)? {
        if h.samples == 0 {
            continue;
        }
        if h.flags & DSD_FLAG == 0 {
            bail!("WavPack: a PCM block in a DSD file");
        }
        if h.flags & INITIAL_BLOCK != 0 {
            group = Some((h.index, h.samples));
            at = 0;
            for o in out.iter_mut() {
                o.clear();
            }
        }
        let Some((index, samples)) = group else { continue }; // a stray block before the first group
        let n = if h.flags & MONO_FLAG != 0 { 1 } else { 2 };
        // (parse_header bounds the count; checked again before anything is sized by it.)
        if h.index != index || h.samples != samples || at + n > channels || samples >= MAX_BLOCK_SAMPLES {
            bail!("WavPack DSD: blocks out of step at sample {}", h.index);
        }
        if let Err(e) = dec.block(buf, &h) {
            match e {
                Damage::Unsupported(m) => bail!("WavPack DSD: {m}"),
                Damage::Corrupt(m) => {
                    log::warn!("WavPack DSD: damaged block at sample {} ({m}), muted", h.index);
                    dec.out.clear();
                    dec.out.resize(samples as usize * n, SILENCE);
                }
            }
        }
        // Interleaved → per channel.
        for (c, o) in out[at..at + n].iter_mut().enumerate() {
            o.extend(dec.out.iter().skip(c).step_by(n));
        }
        at += n;
        if h.flags & FINAL_BLOCK != 0 {
            if at != channels {
                bail!("WavPack DSD: {at} channels where {channels} were announced");
            }
            return Ok(true);
        }
    }
    Ok(false)
}

#[derive(Debug)]
enum Damage {
    /// Not a format this port reads.
    Unsupported(String),
    /// Doesn't decode, or not to what was packed.
    Corrupt(&'static str),
}

/// One stream's decoder: what it decodes lands in `out`, interleaved for a stereo block.
#[derive(Default)]
struct Decoder {
    out: Vec<u8>,
    fast: Fast,
    high: High,
}

impl Decoder {
    fn block(&mut self, block: &[u8], h: &Header) -> std::result::Result<(), Damage> {
        use Damage::*;
        self.out.clear();
        if h.samples >= MAX_BLOCK_SAMPLES {
            return Err(Corrupt("block too long"));
        }
        if h.flags & HYBRID_FLAG != 0 {
            return Err(Unsupported("hybrid (lossy) blocks".into()));
        }
        if h.flags & MONO_DATA == MONO_DATA {
            return Err(Corrupt("mono and false stereo at once"));
        }
        if !checksum_ok(block, h.flags) {
            return Err(Corrupt("block checksum"));
        }
        let mut dsd = None;
        for (id, r) in sub_blocks(block).0 {
            match id {
                ID_DSD_BLOCK => dsd = Some(r),
                ID_DUMMY | ID_CHANNEL_INFO => {}
                _ if id & ID_OPTIONAL_DATA != 0 => {}
                _ => return Err(Unsupported(format!("sub-block {id:#x} in a DSD block"))),
            }
        }
        let d = &block[dsd.ok_or(Corrupt("no DSD data"))?];
        if d.len() < 2 || d[0] > 31 {
            return Err(Corrupt("DSD data header"));
        }
        let mono = h.flags & MONO_DATA != 0;
        let count = h.samples as usize * if mono { 1 } else { 2 };
        let mut crc = u32::MAX;
        match d[1] {
            0 => {
                let raw = &d[2..];
                if raw.len() != count {
                    return Err(Corrupt("raw DSD length"));
                }
                self.out.extend_from_slice(raw);
            }
            1 => self.fast.decode(&d[2..], mono, count, &mut self.out).ok_or(Corrupt("fast mode data"))?,
            3 => self.high.decode(&d[2..], mono, h.samples as usize, &mut self.out).ok_or(Corrupt("high mode data"))?,
            m => return Err(Unsupported(format!("unknown DSD coding mode {m}"))),
        }
        for &v in &self.out {
            crc = crc.wrapping_mul(3).wrapping_add(v as u32);
        }
        if crc != h.crc {
            return Err(Corrupt("DSD checksum"));
        }
        if h.flags & FALSE_STEREO != 0 {
            // Both channels were the same: stored once.
            let m = std::mem::take(&mut self.out);
            self.out.extend(m.iter().flat_map(|&v| [v, v]));
        }
        Ok(())
    }
}

/// True when the range coder's top byte is settled and the next input byte can come in.
#[inline(always)]
fn byte_ready(high: u32, low: u32) -> bool {
    (high ^ low) & 0xff00_0000 == 0
}

// ---------------------------------------------------------------------------------------------
// "fast" mode: a range coder over per-history byte probabilities
// ---------------------------------------------------------------------------------------------

#[derive(Default)]
struct Fast {
    probabilities: Vec<[u8; 256]>,
    summed: Vec<[u16; 256]>,
    /// Each bin's bytes, each repeated as often as its probability, back to back.
    lookup: Vec<u8>,
    starts: Vec<usize>,
}

impl Fast {
    /// `init_dsd_block_fast` + `decode_fast`: `count` bytes (both channels together) into `out`.
    fn decode(&mut self, d: &[u8], mono: bool, count: usize, out: &mut Vec<u8>) -> Option<()> {
        let mut p = 0;
        let history_bits = *d.get(p)?;
        p += 1;
        if p == d.len() || history_bits > MAX_HISTORY_BITS {
            return None;
        }
        let bins = 1usize << history_bits;
        let max_probability = d[p];
        p += 1;
        self.probabilities.clear();
        self.probabilities.resize(bins, [0; 256]);
        if max_probability < 0xff {
            // Run-length coded: codes above the maximum stand for that many zeros.
            let total = bins * 256;
            let mut o = 0;
            while o < total && p < d.len() {
                let code = d[p];
                p += 1;
                if code > max_probability {
                    let z = (code - max_probability) as usize;
                    o = (o + z).min(total); // already zeroed
                } else if code != 0 {
                    self.probabilities[o / 256][o % 256] = code;
                    o += 1;
                } else {
                    break;
                }
            }
            if o < total {
                return None;
            }
            if p < d.len() {
                p += 1;
                if d[p - 1] != 0 {
                    return None;
                }
            }
        } else if d.len() - p > bins * 256 {
            for (b, row) in self.probabilities.iter_mut().enumerate() {
                row.copy_from_slice(&d[p + b * 256..p + (b + 1) * 256]);
            }
            p += bins * 256;
        } else {
            return None;
        }
        self.summed.clear();
        self.summed.resize(bins, [0; 256]);
        self.lookup.clear();
        self.starts.clear();
        for (probs, summed) in self.probabilities.iter().zip(self.summed.iter_mut()) {
            let mut sum = 0u32;
            for (s, &pr) in summed.iter_mut().zip(probs) {
                sum += pr as u32;
                *s = sum as u16;
            }
            self.starts.push(self.lookup.len());
            if sum > 0 {
                if self.lookup.len() + sum as usize > bins * MAX_BYTES_PER_BIN {
                    return None;
                }
                for (v, &pr) in probs.iter().enumerate() {
                    self.lookup.extend(std::iter::repeat_n(v as u8, pr as usize));
                }
            }
        }
        if d.len() - p < 4 {
            return None;
        }
        let mut value = u32::from_be_bytes(d[p..p + 4].try_into().unwrap());
        p += 4;
        let (mut low, mut high) = (0u32, u32::MAX);
        let (mut p0, mut p1) = (0usize, 0usize);
        let mask = bins - 1;
        out.reserve(count);
        for _ in 0..count {
            let sums = &self.summed[p0];
            let total = sums[255] as u32;
            if total == 0 {
                return None;
            }
            let mut mult = high.wrapping_sub(low) / total;
            if mult == 0 {
                if d.len() - p < 4 {
                    return None;
                }
                value = u32::from_be_bytes(d[p..p + 4].try_into().unwrap());
                p += 4;
                low = 0;
                high = u32::MAX;
                mult = high / total;
                if mult == 0 {
                    return None;
                }
            }
            let index = value.wrapping_sub(low) / mult;
            if index >= total {
                return None;
            }
            let code = self.lookup[self.starts[p0] + index as usize];
            if code != 0 {
                low = low.wrapping_add((sums[code as usize - 1] as u32).wrapping_mul(mult));
            }
            high = low.wrapping_add((self.probabilities[p0][code as usize] as u32).wrapping_mul(mult)).wrapping_sub(1);
            out.push(code);
            if mono {
                p0 = code as usize & mask;
            } else {
                p0 = p1;
                p1 = code as usize & mask;
            }
            while byte_ready(high, low) {
                value = (value << 8) | *d.get(p)? as u32;
                p += 1;
                high = (high << 8) | 0xff;
                low <<= 8;
            }
        }
        Some(())
    }
}

// ---------------------------------------------------------------------------------------------
// "high" mode: bit by bit, each bit's odds from an adaptive filter over the bits before it
// ---------------------------------------------------------------------------------------------

const PTABLE_BINS: usize = 256;
const UP: i32 = 0x0100_00fe;
const DOWN: i32 = 0x0001_0000;
const DECAY: u32 = 8;
const PRECISION: u32 = 20;
const VALUE_ONE: i32 = 1 << PRECISION;
const PRECISION_USE: u32 = 12;
const RATE_S: i32 = 20;

#[derive(Default, Clone, Copy)]
struct Filters {
    filter0: i32,
    filter1: i32,
    filter2: i32,
    filter3: i32,
    filter4: i32,
    filter5: i32,
    filter6: i32,
    factor: i32,
    byte: i32,
    value: i32,
}

struct High {
    ptable: [i32; PTABLE_BINS],
}

impl Default for High {
    fn default() -> Self {
        Self { ptable: [0; PTABLE_BINS] }
    }
}

fn init_ptable(table: &mut [i32; PTABLE_BINS], rate_i: i32, rate_s: i32) {
    let mut value: i32 = 0x0080_8000;
    let mut rate = rate_i << 8;
    for _ in 0..(rate + 128) >> 8 {
        value += (DOWN - value) >> DECAY;
    }
    for i in 0..PTABLE_BINS / 2 {
        table[i] = value;
        table[PTABLE_BINS - 1 - i] = 0x0100_ffff - value;
        if value > 0x0001_0000 {
            rate += (rate * rate_s + 128) >> 8;
            for _ in 0..(rate + 64) >> 7 {
                value += (DOWN - value) >> DECAY;
            }
        }
    }
}

/// The range coder's state.
struct Coder<'a> {
    d: &'a [u8],
    p: usize,
    value: u32,
    low: u32,
    high: u32,
}

impl High {
    /// `init_dsd_block_high` + `decode_high`: `samples` bytes per channel into `out`.
    fn decode(&mut self, d: &[u8], mono: bool, samples: usize, out: &mut Vec<u8>) -> Option<()> {
        let chans = if mono { 1 } else { 2 };
        if d.len() < if mono { 13 } else { 20 } {
            return None;
        }
        let (rate_i, rate_s) = (d[0] as i32, d[1] as i32);
        if rate_s != RATE_S {
            return None;
        }
        init_ptable(&mut self.ptable, rate_i, rate_s);
        let mut sp = [Filters::default(); 2];
        let mut p = 2;
        for f in sp.iter_mut().take(chans) {
            f.filter1 = (d[p] as i32) << (PRECISION - 8);
            f.filter2 = (d[p + 1] as i32) << (PRECISION - 8);
            f.filter3 = (d[p + 2] as i32) << (PRECISION - 8);
            f.filter4 = (d[p + 3] as i32) << (PRECISION - 8);
            f.filter5 = (d[p + 4] as i32) << (PRECISION - 8);
            f.filter6 = 0;
            f.factor = u16::from_le_bytes([d[p + 5], d[p + 6]]) as i16 as i32;
            p += 7;
        }
        let value = u32::from_be_bytes(d[p..p + 4].try_into().unwrap());
        let mut c = Coder { d, p: p + 4, value, low: 0, high: u32::MAX };
        out.reserve(samples * chans);
        if mono {
            run::<1>((&mut sp[..1]).try_into().unwrap(), &mut self.ptable, &mut c, samples, out)
        } else {
            run(&mut sp, &mut self.ptable, &mut c, samples, out)
        }
    }
}

/// `decode_high`'s loop, for one channel or two (a constant, so each gets its own tight loop).
fn run<const CH: usize>(sp: &mut [Filters; CH], ptable: &mut [i32; PTABLE_BINS], c: &mut Coder, samples: usize, out: &mut Vec<u8>) -> Option<()> {
    for _ in 0..samples {
        for f in sp.iter_mut() {
            f.value = f.filter1.wrapping_sub(f.filter5).wrapping_add(f.filter6.wrapping_mul(f.factor) >> 2);
        }
        for _ in 0..8 {
            for f in sp.iter_mut() {
                bit(f, ptable, c)?;
            }
        }
        for f in sp.iter_mut() {
            out.push(f.byte as u8);
            f.factor = f.factor.wrapping_sub(f.factor.wrapping_add(512) >> 10);
        }
    }
    Some(())
}

/// One bit of one channel (the body of `decode_high`'s inner loop).
#[inline(always)]
fn bit(f: &mut Filters, ptable: &mut [i32; PTABLE_BINS], c: &mut Coder) -> Option<()> {
    let pp = &mut ptable[((f.value >> (PRECISION - PRECISION_USE)) & (PTABLE_BINS as i32 - 1)) as usize];
    let split = c.low.wrapping_add(((c.high.wrapping_sub(c.low)) >> 8).wrapping_mul((*pp >> 16) as u32));
    if c.value <= split {
        c.high = split;
        *pp += (UP - *pp) >> DECAY;
        f.filter0 = -1;
    } else {
        c.low = split.wrapping_add(1);
        *pp += (DOWN - *pp) >> DECAY;
        f.filter0 = 0;
    }
    while byte_ready(c.high, c.low) {
        c.value = (c.value << 8) | *c.d.get(c.p)? as u32;
        c.p += 1;
        c.high = (c.high << 8) | 0xff;
        c.low <<= 8;
    }
    f.value = f.value.wrapping_add(f.filter6.wrapping_mul(8));
    f.byte = (f.byte << 1) | (f.filter0 & 1);
    f.factor = f.factor.wrapping_add((((f.value ^ f.filter0) >> 31) | 1) & ((f.value ^ f.value.wrapping_sub(f.filter6.wrapping_mul(16))) >> 31));
    f.filter1 = f.filter1.wrapping_add(((f.filter0 & VALUE_ONE).wrapping_sub(f.filter1)) >> 6);
    f.filter2 = f.filter2.wrapping_add(((f.filter0 & VALUE_ONE).wrapping_sub(f.filter2)) >> 4);
    f.filter3 = f.filter3.wrapping_add((f.filter2.wrapping_sub(f.filter3)) >> 4);
    f.filter4 = f.filter4.wrapping_add((f.filter3.wrapping_sub(f.filter4)) >> 4);
    f.value = (f.filter4.wrapping_sub(f.filter5)) >> 4;
    f.filter5 = f.filter5.wrapping_add(f.value);
    f.filter6 = f.filter6.wrapping_add((f.value.wrapping_sub(f.filter6)) >> 3);
    f.value = f.filter1.wrapping_sub(f.filter5).wrapping_add(f.filter6.wrapping_mul(f.factor) >> 2);
    Some(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dsd::{DSD64, DsdMode, modulate, write_dff, write_dff_for, write_dsf};
    use std::path::PathBuf;
    use std::process::Command;
    use std::time::Duration;

    /// Two tiny files made by `wavpack` 5.9 from the same 4195 bytes per channel of a stereo
    /// DSD64 tone, in blocks of 2048: one fast-mode block and two stored raw (the fast coder
    /// couldn't shrink them), and three high-mode blocks.
    const FAST_RAW: &[u8] = include_bytes!("../tests/data/dsd64-fast-raw.wv");
    const HIGH: &[u8] = include_bytes!("../tests/data/dsd64-high.wv");

    fn tmp(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("bitspring-wvdsd-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        dir.join(name)
    }

    fn fixture(name: &str, bytes: &[u8]) -> PathBuf {
        let p = tmp(name);
        std::fs::write(&p, bytes).unwrap();
        p
    }

    fn read(path: &Path, from: u64) -> Vec<Vec<u8>> {
        let mut got: Vec<Vec<u8>> = Vec::new();
        read_bitstream(path, from, |runs| {
            got.resize(runs.len(), Vec::new());
            for (g, r) in got.iter_mut().zip(runs) {
                g.extend_from_slice(r);
            }
            true
        })
        .unwrap();
        got
    }

    /// `part` (read from byte `from`) is `whole` from there on.
    fn same_from(part: &[Vec<u8>], whole: &[Vec<u8>], from: u64) -> bool {
        whole.iter().enumerate().all(|(c, w)| {
            let want = &w[(from as usize).min(w.len())..];
            part.get(c).map_or(want.is_empty(), |p| p[..] == *want)
        })
    }

    /// Every block of a file decoded strictly (no muting); the coding modes met, in order.
    fn decode_strictly(bytes: &[u8]) -> Vec<u8> {
        let mut modes = Vec::new();
        let mut at = 0;
        let mut dec = Decoder::default();
        while let Some(h) = parse_header(&bytes[at.min(bytes.len())..]) {
            let block = &bytes[at..at + h.len as usize];
            if h.samples > 0 {
                dec.block(block, &h).unwrap_or_else(|e| panic!("block at {}: {e:?}", h.index));
                let r = sub_blocks(block).0.into_iter().find(|s| s.0 == ID_DSD_BLOCK).unwrap().1;
                modes.push(block[r.start + 1]);
            }
            at += h.len as usize;
        }
        modes
    }

    #[test]
    fn fixtures_decode_with_every_checksum_right() {
        assert_eq!(decode_strictly(FAST_RAW), [1, 0, 0]);
        assert_eq!(decode_strictly(HIGH), [3, 3, 3]);
        let (a, b) = (fixture("fast.wv", FAST_RAW), fixture("high.wv", HIGH));
        // The same source went into both, and the checksums say each decodes to what was packed.
        let (x, y) = (read(&a, 0), read(&b, 0));
        assert_eq!(x.len(), 2);
        assert_eq!(x[0].len(), 4195);
        assert!(x == y, "fast and high decode differently");
        assert_ne!(x[0], x[1]); // 1 kHz left, 3 kHz right
        for from in [STEP / 2, 2048, 4000, 4195, 9999] {
            assert!(same_from(&read(&b, from), &x, from), "from {from}");
        }
        let h = crate::dsd::probe(&a).unwrap();
        assert_eq!((h.rate, h.channels, h.samples, h.container), (DSD64, 2, 4195 * 8, "WavPack"));
    }

    #[test]
    fn plays_through_the_dsd_path_and_shows_in_the_library() {
        let p = fixture("play.wv", HIGH);
        assert!(crate::dsd::is_dsd_path(&p));
        let bits = read(&p, 0);
        let t = crate::open_file(&p, DsdMode::Dop).unwrap();
        assert!(t.wait_for(usize::MAX, Duration::from_secs(10)));
        assert_eq!(t.error(), None);
        assert!(t.is_dop());
        assert_eq!(t.frames(), 4195 / 2);
        for f in [0, 1, 1000, t.frames() - 1] {
            for (c, b) in bits.iter().enumerate() {
                assert_eq!(t.dop_payload(f, c), u16::from_be_bytes([b[2 * f], b[2 * f + 1]]));
            }
        }
        let t = crate::open_file(&p, DsdMode::Pcm).unwrap();
        assert!(t.wait_for(usize::MAX, Duration::from_secs(10)));
        assert_eq!((t.sample_rate, t.error()), (176_400, None));
        assert!(t.frames() > 2000);

        let (info, _) = crate::library::scan_file(&p).unwrap();
        assert_eq!((info.sample_rate, info.bits, info.channels, info.format.as_str()), (DSD64, Some(1), 2, "WavPack"));
        assert!((info.duration - 4195.0 * 8.0 / DSD64 as f64).abs() < 1e-9);
        assert_eq!(crate::dsd::dsd_name(info.sample_rate), "DSD64");
        let _ = std::fs::remove_file(p);
    }

    /// The tag editor's library (lofty) can't read DSD in WavPack: such files aren't offered
    /// for editing, as DSF and DSDIFF aren't, and the file is left alone.
    #[test]
    fn tags_are_not_edited() {
        let p = fixture("tags.wv", HIGH);
        assert!(!crate::tags::can_edit(&p.to_string_lossy()));
        // The library says so too, without opening the file again.
        let (info, _) = crate::library::scan_file(&p).unwrap();
        assert!(!crate::tags::can_edit_track(&info));
        let edit = crate::tags::TagEdit { title: Some("Tone".into()), ..Default::default() };
        assert!(crate::tags::write(&p, &edit).is_err());
        assert!(std::fs::read(&p).unwrap() == HIGH);
        let _ = std::fs::remove_file(p);
    }

    /// A header claiming more samples than a block can hold is no header, and the decoder
    /// refuses such a count before sizing anything by it.
    #[test]
    fn forged_sample_counts_are_refused() {
        let mut v = HIGH.to_vec();
        let ok = parse_header(&v).unwrap();
        for samples in [MAX_BLOCK_SAMPLES, 0x7fff_ffff, u32::MAX] {
            v[20..24].copy_from_slice(&samples.to_le_bytes());
            assert!(parse_header(&v).is_none(), "{samples:#x}");
            let forged = Header { samples, ..ok };
            assert!(matches!(Decoder::default().block(&HIGH[..ok.len as usize], &forged), Err(Damage::Corrupt(_))));
        }
        // In a file: that block is skipped as junk; the rest plays, nothing huge is made.
        let p = tmp("forged-count.wv");
        std::fs::write(&p, &v).unwrap();
        let mut bytes = 0;
        let _ = read_bitstream(&p, 0, |runs| {
            bytes += runs[0].len();
            true
        });
        assert!(bytes <= 4195);
        let _ = std::fs::remove_file(p);
    }

    /// Bytes flipped anywhere, files cut short: never a panic, never more audio than the
    /// header could claim, and the stream ends.
    #[test]
    fn damaged_files_are_contained() {
        for (n, src) in [FAST_RAW, HIGH].into_iter().enumerate() {
            let mut seed = 0x2545_f491_4f6c_dd1du64;
            for round in 0..300 {
                let mut v = src.to_vec();
                for _ in 0..1 + round % 4 {
                    seed ^= seed << 13;
                    seed ^= seed >> 7;
                    seed ^= seed << 17;
                    let at = (seed % v.len() as u64) as usize;
                    v[at] ^= (seed >> 32) as u8 | 1;
                }
                if round % 7 == 0 {
                    v.truncate((seed >> 40) as usize % v.len());
                }
                let p = tmp(&format!("bad{n}-{round}.wv"));
                std::fs::write(&p, &v).unwrap();
                if let Ok(h) = probe(&p) {
                    assert!(h.samples <= (v.len() as u64 / 32 + 1) * 0x30000 * 8);
                    let mut bytes = 0;
                    let _ = read_bitstream(&p, 0, |runs| {
                        bytes += runs[0].len();
                        true
                    });
                    assert!(bytes as u64 <= h.samples / 8 + 0x30000);
                }
                let _ = std::fs::remove_file(p);
            }
        }
        // Every high-mode table rate a block can ask for.
        let mut t = [0; PTABLE_BINS];
        for r in 0..=255 {
            init_ptable(&mut t, r, RATE_S);
        }
    }

    /// Recompute a block's own checksum after editing it.
    fn reseal(block: &mut [u8]) {
        let (subs, _) = sub_blocks(block);
        let r = subs.into_iter().find(|s| s.0 == ID_BLOCK_CHECKSUM).unwrap().1;
        let sum = word_sum(&block[..r.start - 2]);
        if r.len() == 4 {
            block[r].copy_from_slice(&sum.to_le_bytes());
        } else {
            let s = sum ^ (sum >> 16);
            block[r].copy_from_slice(&(s as u16).to_le_bytes());
        }
    }

    #[test]
    fn an_unknown_coder_is_an_error_and_a_bad_block_is_muted() {
        let len = parse_header(HIGH).unwrap().len as usize;
        let dsd = sub_blocks(&HIGH[..len]).0.into_iter().find(|s| s.0 == ID_DSD_BLOCK).unwrap().1;
        // Mode 2 (no such coder), its checksum made right again.
        let mut v = HIGH.to_vec();
        v[dsd.start + 1] = 2;
        reseal(&mut v[..len]);
        let p = tmp("mode2.wv");
        std::fs::write(&p, &v).unwrap();
        let e = read_bitstream(&p, 0, |_| true).unwrap_err().to_string();
        assert!(e.contains("unknown DSD coding mode 2"), "{e}");
        // An audio byte changed: the DSD checksum catches it and the block plays as silence.
        let mut v = HIGH.to_vec();
        v[dsd.start + 40] ^= 0x10;
        reseal(&mut v[..len]);
        std::fs::write(&p, &v).unwrap();
        let got = read(&p, 0);
        let want = read(&fixture("ok.wv", HIGH), 0);
        assert!(got[0][..2048].iter().all(|&b| b == SILENCE));
        assert_eq!(got[0][2048..], want[0][2048..]);
        let _ = std::fs::remove_file(p);
    }

    // ----- against the reference encoder and decoder, where `wavpack` is installed -----

    fn have_wavpack() -> bool {
        let ok = Command::new("wavpack").arg("--version").output().is_ok_and(|o| o.status.success())
            && Command::new("wvunpack").arg("--version").output().is_ok_and(|o| o.status.success());
        if !ok {
            eprintln!("wavpack/wvunpack not on PATH: skipped");
        }
        ok
    }

    fn wavpack(src: &Path, args: &[&str], out: &Path) {
        let s = Command::new("wavpack").args(["-q", "-y"]).args(args).arg(src).arg("-o").arg(out).status().unwrap();
        assert!(s.success(), "wavpack {args:?} {}", src.display());
    }

    /// `wvunpack --raw`: the reference decoder's bytes (interleaved), per channel.
    fn wvunpack(wv: &Path, channels: usize) -> Vec<Vec<u8>> {
        let raw = wv.with_extension("raw");
        let s = Command::new("wvunpack").args(["-q", "-y", "--raw"]).arg(wv).arg("-o").arg(&raw).status().unwrap();
        assert!(s.success());
        let v = std::fs::read(&raw).unwrap();
        let _ = std::fs::remove_file(raw);
        (0..channels).map(|c| v.iter().skip(c).step_by(channels).copied().collect()).collect()
    }

    fn tone(c: usize, t: f64) -> f64 {
        let f = [1000.0, 3000.0, 500.0, 60.0, 7000.0, 2000.0][c % 6];
        0.5 * (2.0 * std::f64::consts::PI * f * t).sin()
    }

    /// Every mode, rate and layout `wavpack` makes: our bytes are the source's, byte for
    /// byte, and the reference decoder's; and from a later start, the source's from there.
    #[test]
    fn matches_the_source_and_the_reference_decoder() {
        if !have_wavpack() {
            return;
        }
        type Signal = fn(usize, f64) -> f64;
        // (name, rate, channels, seconds, signal, wavpack options, DSDIFF source)
        type Case = (&'static str, u32, usize, f64, Signal, &'static [&'static str], bool);
        let same: Signal = |_, t| tone(0, t);
        let noise: Signal = |c, t| {
            let x = ((t * 2_822_400.0) as u64 + c as u64 * 7_919).wrapping_mul(0x9e37_79b9_7f4a_7c15);
            ((x >> 11) as f64 / (1u64 << 53) as f64) * 1.6 - 0.8
        };
        let cases: &[Case] = &[
            ("default", DSD64, 2, 0.4, tone, &[], false),
            ("fast", DSD64, 2, 0.4, tone, &["-f"], false),
            ("high", DSD64, 2, 0.4, tone, &["-h"], false),
            ("very-high", DSD64, 2, 0.3, tone, &["-hh"], false),
            ("dsd128", DSD64 * 2, 2, 0.3, tone, &["-h"], false),
            ("dsd256", DSD64 * 4, 2, 0.2, tone, &[], false),
            ("mono-high", DSD64, 1, 0.3, tone, &["-h"], false),
            ("mono-fast", DSD64, 1, 0.3, tone, &[], false),
            ("false-stereo", DSD64, 2, 0.3, same, &["-h"], false),
            ("noise", DSD64, 2, 0.2, noise, &[], false),
            // Blocks too short for the fast coder's tables to pay: stored raw.
            ("small-blocks", DSD64, 2, 0.05, tone, &["--blocksize=2048"], false),
            ("from-dff", DSD64, 2, 0.3, tone, &["-h"], true),
            ("six-channels", DSD64, 6, 0.2, tone, &["-h"], true),
            ("48k-family", 3_072_000, 2, 0.2, tone, &["-h"], false),
        ];
        let mut seen = std::collections::BTreeSet::new();
        for &(name, rate, ch, secs, signal, args, dff) in cases {
            let bits = modulate(rate, ch, secs, signal);
            let src = tmp(&format!("{name}.{}", if dff { "dff" } else { "dsf" }));
            if dff { write_dff(&src, rate, &bits) } else { write_dsf(&src, rate, &bits) }.unwrap();
            let wv = tmp(&format!("{name}.wv"));
            wavpack(&src, args, &wv);
            let modes = decode_strictly(&std::fs::read(&wv).unwrap());
            seen.extend(modes.iter().copied());

            assert!(crate::dsd::is_dsd_path(&wv), "{name}");
            let h = crate::dsd::probe(&wv).unwrap();
            assert_eq!((h.rate, h.channels, h.samples), (rate, ch, bits[0].len() as u64 * 8), "{name}");
            let got = read(&wv, 0);
            assert_eq!(got.len(), ch, "{name}");
            for (c, (g, b)) in got.iter().zip(&bits).enumerate() {
                assert!(g == b, "{name}: channel {c} differs from the source");
            }
            assert!(got == wvunpack(&wv, ch), "{name}: differs from wvunpack");
            for from in [STEP, 7 * STEP, bits[0].len() as u64 / STEP * STEP] {
                assert!(same_from(&read(&wv, from), &bits, from), "{name}: from {from}");
            }
            eprintln!("ok {name}: modes {modes:?}");
            for p in [src, wv] {
                let _ = std::fs::remove_file(p);
            }
        }
        assert!([0, 1, 3].iter().all(|m| seen.contains(m)), "modes met: {seen:?}");
    }

    /// Opened in the middle, it plays what the whole file has there (as DSF and DFF do).
    #[test]
    fn opened_in_the_middle() {
        if !have_wavpack() {
            return;
        }
        let bits = modulate(DSD64, 2, 2.0, tone);
        let src = tmp("mid.dsf");
        write_dsf(&src, DSD64, &bits).unwrap();
        let p = tmp("mid.wv");
        wavpack(&src, &["-h"], &p);
        // Long enough for the seek to bisect: from any start, the source from there.
        assert!(std::fs::metadata(&p).unwrap().len() > 1 << 19);
        for k in [0, 1, 5, 6, 37, 51, 52, 60, 85, 86, 119, 150, 171, 172, 400] {
            let from = k * STEP;
            assert!(same_from(&read(&p, from), &bits, from), "from {from}");
        }
        for mode in [DsdMode::Dop, DsdMode::Pcm] {
            let whole = crate::open_file(&p, mode).unwrap();
            let part = crate::open_file_at(&p, mode, 0.4).unwrap();
            assert!(whole.wait_for(usize::MAX, Duration::from_secs(20)) && part.wait_for(usize::MAX, Duration::from_secs(20)));
            let at = (0.4 * part.sample_rate as f64) as usize;
            assert_eq!(part.held_from(), at);
            assert_eq!(part.frames(), whole.frames());
            for f in (at..whole.frames()).step_by(997) {
                for c in 0..2 {
                    if mode == DsdMode::Dop {
                        assert_eq!(part.dop_payload(f, c), whole.dop_payload(f, c), "DoP frame {f}");
                    } else {
                        assert_eq!(part.sample(f, c), whole.sample(f, c), "PCM frame {f}");
                    }
                }
            }
        }
        for p in [src, p] {
            let _ = std::fs::remove_file(p);
        }
    }

    /// ID_CHANNEL_INFO in both its layouts; a mask places the channels only when it names
    /// one speaker for each.
    #[test]
    fn channel_info_carries_the_mask() {
        use crate::channels::Speaker::*;
        // Short: the count, then the mask, lowest byte first.
        assert_eq!(channel_info(&[2]), (2, 0));
        assert_eq!(channel_info(&[4, 0x0f]), (4, 0x0f));
        assert_eq!(channel_info(&[6, 0x0f, 0x06]), (6, 0x60f));
        assert_eq!(channel_info(&[8, 0x3f, 0x06, 0, 0]), (8, 0x63f));
        // Long: the count less one (low byte, then byte 2's low nibble), streams, the mask.
        assert_eq!(channel_info(&[3, 2, 0, 0x0f, 0, 0]), (4, 0x0f));
        assert_eq!(channel_info(&[5, 3, 0x10, 0x0f, 0x06, 0, 0]), (6, 0x60f));
        assert_eq!(channel_info(&[0xff, 0, 0x21, 0, 0, 0, 0x80]), (0x200, 0x8000_0000));

        assert_eq!(speakers(0x0f, 4), Some(vec![FrontLeft, FrontRight, FrontCenter, Lfe]));
        assert_eq!(speakers(0x60f, 6), Some(vec![FrontLeft, FrontRight, FrontCenter, Lfe, SideLeft, SideRight]));
        // No mask, or one that places too few or too many: the count decides.
        for (mask, ch) in [(0, 4), (0x4, 4), (0x3, 4), (0x3f, 4)] {
            assert_eq!(speakers(mask, ch), None, "{mask:#x} for {ch}");
        }
    }

    /// The speakers a file names reach the track (an FL FR FC LFE file isn't quad); a file
    /// that names none, or not all, plays in the usual layout for its count.
    #[test]
    fn channel_masks_place_the_speakers() {
        if !have_wavpack() {
            return;
        }
        use crate::channels::{Speaker, Speaker::*, default_layout};
        // (name, channels, wavpack options, DSDIFF source, its channels numbered, speakers, a mask)
        type Case = (&'static str, usize, &'static [&'static str], bool, bool, Vec<Speaker>, bool);
        let cases: &[Case] = &[
            // wavpack takes a channel order only for a file that names none.
            ("four-3.1", 4, &["--channel-order=FL,FR,FC,LFE"], true, true, vec![FrontLeft, FrontRight, FrontCenter, Lfe], true),
            ("six-5.1-side", 6, &["--channel-order=FL,FR,FC,LFE,SL,SR"], true, true, vec![FrontLeft, FrontRight, FrontCenter, Lfe, SideLeft, SideRight], true),
            // Numbered (C000…): unassigned, no mask.
            ("four-unnamed", 4, &[], true, true, default_layout(4), false),
            // Our DSDIFF names a 5.1 file's channels; wavpack makes them a mask.
            ("six-named", 6, &[], true, false, default_layout(6), true),
            // Our DSF says mono for these: wavpack keeps FC, one speaker for four channels.
            ("four-partial", 4, &[], false, false, default_layout(4), false),
        ];
        for (name, ch, args, dff, numbered, want, mask) in cases {
            let bits = modulate(DSD64, *ch, 0.05, tone);
            let src = tmp(&format!("{name}.{}", if *dff { "dff" } else { "dsf" }));
            let labels = numbered.then(|| vec![Other; *ch]);
            if *dff { write_dff_for(&src, DSD64, &bits, labels.as_deref()) } else { write_dsf(&src, DSD64, &bits) }.unwrap();
            let wv = tmp(&format!("{name}.wv"));
            wavpack(&src, args, &wv);
            let h = crate::dsd::probe(&wv).unwrap();
            assert_eq!(h.channels, *ch, "{name}");
            assert_eq!(h.speakers.is_some(), *mask, "{name}");
            for mode in [DsdMode::Dop, DsdMode::Pcm] {
                let t = crate::open_file(&wv, mode).unwrap();
                assert_eq!(&t.layout, want, "{name} {mode:?}");
                assert!(t.wait_for(usize::MAX, Duration::from_secs(10)));
                assert_eq!(t.error(), None, "{name} {mode:?}");
            }
            assert!(read(&wv, 0) == bits, "{name}: differs from the source");
            for p in [src, wv] {
                let _ = std::fs::remove_file(p);
            }
        }
        assert_eq!(crate::channels::name(&cases[0].5), "3.1");
    }

    /// Decode speed of a file ($BITSPRING_WV_DSD) as a multiple of real time. Ignored by
    /// default: `cargo test --release -p hifi-engine --lib wavpack_dsd::tests::speed -- --ignored --nocapture`.
    #[test]
    #[ignore]
    fn speed() {
        let p = PathBuf::from(std::env::var("BITSPRING_WV_DSD").expect("BITSPRING_WV_DSD"));
        let h = probe(&p).unwrap();
        let t0 = std::time::Instant::now();
        let mut bytes = 0u64;
        read_bitstream(&p, 0, |runs| {
            bytes += runs[0].len() as u64;
            true
        })
        .unwrap();
        let secs = bytes as f64 * 8.0 / h.rate as f64;
        let took = t0.elapsed().as_secs_f64();
        eprintln!("{}: {secs:.1} s of {} × {} ch in {took:.3} s: {:.0}× real time", p.display(), crate::dsd::dsd_name(h.rate), h.channels, secs / took);
    }
}
