//! The DTS Coherent Acoustics decoder (ETSI TS 102 114) behind [`crate::dts`]: frames found in
//! a byte stream, decoded to PCM.
//!
//! Only the core is decoded: up to 5.1 channels at up to 48 kHz, which is all of a DTS-CD and
//! of most `.dts` files. The extensions some streams add on top (6.1, 96 kHz, lossless) are
//! skipped; the core alone is the whole programme. The reconstruction follows FFmpeg's decoder
//! (`libavcodec/dca_core.c`, whose tables [`crate::dts_tables`] holds), so the output matches
//! the reference decoder's to rounding (checked on real files: `tests::against_ffmpeg`).
//!
//! A stream comes in one of four packings: 16-bit words, big- or little-endian, or 14 bits of
//! every 16-bit word, either way round (what a CD carries: no sample can then come near full
//! scale on a player that doesn't decode it). [`Framer`] finds the frames in any of them and
//! hands them on in the plain big-endian form; [`Decoder`] turns those into PCM; [`Stream`]
//! puts the PCM where each frame was in the stream (in PCM carrying DTS), or each frame's
//! right after the last (a `.dts` file). [`Sniffer`] tells DTS hidden in PCM from music.

use std::sync::LazyLock;

use crate::channels::Speaker;
use crate::dts_tables as t;

/// Subbands of the core filter bank.
const SUBBANDS: usize = 32;
/// Subband samples per subsubframe.
const SSF_SAMPLES: usize = 8;
/// Subband samples a frame can hold (NBLKS has 7 bits).
const MAX_BLOCKS: usize = 128;
/// Past subband samples an ADPCM prediction looks at.
const ADPCM_COEFFS: usize = 4;
/// Past LFE samples the LFE interpolation looks at.
const LFE_HISTORY: usize = 8;
/// Primary channels (the LFE channel comes on top).
const MAX_CHANNELS: usize = 5;
/// Bit allocation indexes go up to this.
const ABITS_MAX: u32 = 26;
/// Shortest and longest frame (the 14-bit frame size field, plus one).
pub const MIN_FRAME_BYTES: usize = 96;
pub const MAX_FRAME_BYTES: usize = 16384;

/// The core's sample rates by SFREQ code (0: invalid).
const SAMPLE_RATES: [u32; 16] = [0, 8000, 16000, 32000, 0, 0, 11025, 22050, 44100, 0, 0, 12000, 24000, 48000, 96000, 192000];
/// Primary channels of each channel arrangement (AMODE).
const AMODE_CHANNELS: [usize; 10] = [1, 2, 2, 2, 2, 3, 3, 4, 4, 5];

// ---------------------------------------------------------------------------------------------
// Bits
// ---------------------------------------------------------------------------------------------

/// MSB-first reader. Past the end it reads zeros and says so ([`Bits::overrun`]), so a cut or
/// corrupt frame can't make it panic: the frame fails its checks instead.
struct Bits<'a> {
    data: &'a [u8],
    pos: usize,
}

impl<'a> Bits<'a> {
    fn new(data: &'a [u8]) -> Self {
        Self { data, pos: 0 }
    }

    /// The next 32 bits, left-aligned, without consuming them.
    fn peek32(&self) -> u32 {
        let at = self.pos >> 3;
        let mut v = 0u64;
        for i in 0..5 {
            v = v << 8 | *self.data.get(at + i).unwrap_or(&0) as u64;
        }
        (v << (self.pos & 7) >> 8) as u32
    }

    fn get(&mut self, n: u32) -> u32 {
        if n == 0 {
            return 0;
        }
        let v = self.peek32() >> (32 - n);
        self.pos += n as usize;
        v
    }

    fn get_signed(&mut self, n: u32) -> i32 {
        if n == 0 {
            return 0;
        }
        let v = self.peek32() as i32 >> (32 - n);
        self.pos += n as usize;
        v
    }

    fn flag(&mut self) -> bool {
        self.get(1) == 1
    }

    fn skip(&mut self, n: usize) {
        self.pos += n;
    }

    fn overrun(&self) -> bool {
        self.pos > self.data.len() * 8
    }
}

// ---------------------------------------------------------------------------------------------
// Huffman books
// ---------------------------------------------------------------------------------------------

/// One Huffman book. Its codes, left-aligned in 32 bits, rise with the entries and tile the
/// whole code space, so the entry for the next bits is the last one whose code isn't above them.
struct Book {
    codes: Box<[u32]>,
    lens: Box<[u8]>,
    values: Box<[i16]>,
}

impl Book {
    fn read(&self, b: &mut Bits) -> i32 {
        let next = b.peek32();
        let i = self.codes.partition_point(|&c| c <= next) - 1;
        b.skip(self.lens[i] as usize);
        self.values[i] as i32
    }
}

/// Where each kind of book starts among [`BOOKS`] (see [`t::BOOKS`]).
const QUANT_BOOKS: [usize; 10] = [0, 1, 4, 7, 10, 13, 20, 27, 34, 41];
const ABITS_BOOKS: usize = 48;
const SCALE_BOOKS: usize = 53;
const TMODE_BOOKS: usize = 58;

/// Huffman-coded quantization indexes: how many books each bit allocation (1 to 10) has to
/// choose from, and the bits its choice takes. A choice past the books means block codes
/// (allocations 1 to 7) or plain integers.
const QUANT_GROUP: [u32; 10] = [1, 3, 3, 3, 3, 7, 7, 7, 7, 7];
const QUANT_SEL_BITS: [u32; 10] = [1, 2, 2, 2, 2, 3, 3, 3, 3, 3];
/// Levels of the block-coded allocations 1 to 7, and the bits of one code (four samples).
const BLOCK_LEVELS: [i32; 7] = [3, 5, 7, 9, 13, 17, 25];
const BLOCK_CODE_BITS: [u32; 7] = [7, 10, 12, 13, 15, 17, 19];

static BOOKS: LazyLock<Vec<Book>> = LazyLock::new(|| {
    let mut at = 0;
    t::BOOKS
        .iter()
        .map(|&(n, offset)| {
            let entries = &t::HUFFMAN[at..at + n as usize];
            at += n as usize;
            let mut code = 0u64;
            let mut codes = Vec::with_capacity(entries.len());
            for &[_, len] in entries {
                codes.push(code as u32);
                code += 1 << (32 - len);
            }
            debug_assert_eq!(code, 1 << 32);
            Book {
                codes: codes.into(),
                lens: entries.iter().map(|e| e[1]).collect(),
                values: entries.iter().map(|e| e[0] as i16 + offset).collect(),
            }
        })
        .collect()
});

// ---------------------------------------------------------------------------------------------
// Frame header
// ---------------------------------------------------------------------------------------------

/// A core frame's header (in its plain big-endian 16-bit form).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Header {
    /// The frame's size in its plain 16-bit form.
    pub frame_bytes: usize,
    /// Subband samples per channel (32 PCM samples each).
    pub blocks: usize,
    pub sample_rate: u32,
    /// Channel arrangement (AMODE).
    pub amode: u8,
    /// LFE channel: 0 none, 1 interpolated 128 times, 2 interpolated 64 times.
    pub lfe: u8,
    crc: bool,
    drc: bool,
    sync_ssf: bool,
    predictor_history: bool,
    perfect_filter: bool,
    lossless: bool,
    sumdiff_front: bool,
    sumdiff_surround: bool,
    /// Header bits (13 or 15 bytes' worth).
    bits: usize,
}

impl Header {
    /// PCM samples per channel a frame decodes to.
    pub fn samples(&self) -> usize {
        self.blocks * SUBBANDS
    }

    /// The speakers the decoded channels are for, in the order they come out.
    pub fn layout(&self) -> Vec<Speaker> {
        use Speaker::*;
        let mut v: Vec<Speaker> = match self.amode {
            0 => vec![FrontCenter],
            1..=4 => vec![FrontLeft, FrontRight],
            5 => vec![FrontLeft, FrontRight, FrontCenter],
            6 => vec![FrontLeft, FrontRight, BackCenter],
            7 => vec![FrontLeft, FrontRight, FrontCenter, BackCenter],
            8 => vec![FrontLeft, FrontRight, SideLeft, SideRight],
            _ => vec![FrontLeft, FrontRight, FrontCenter, SideLeft, SideRight],
        };
        if self.lfe != 0 {
            // After the fronts, as WAVE orders them.
            let at = v.iter().position(|&s| !matches!(s, FrontLeft | FrontRight | FrontCenter)).unwrap_or(v.len());
            v.insert(at, Lfe);
        }
        v
    }

    pub fn channels(&self) -> usize {
        AMODE_CHANNELS[self.amode as usize] + (self.lfe != 0) as usize
    }

    /// Of the same stream as `other`: what doesn't change from frame to frame (their sizes
    /// can).
    pub fn alike(&self, other: &Header) -> bool {
        (self.amode, self.lfe, self.sample_rate, self.blocks) == (other.amode, other.lfe, other.sample_rate, other.blocks)
    }
}

/// The header of the frame `b` starts with (plain big-endian form), when it is one this
/// decoder plays: up to 5.1 channels, whole blocks of samples. (A stream's last frame may be
/// flagged as a termination frame: it plays like any other.)
pub fn parse_header(b: &[u8]) -> Option<Header> {
    let mut r = Bits::new(b.get(..16)?);
    if r.get(32) != 0x7ffe_8001 {
        return None;
    }
    r.skip(1); // normal or termination frame
    let deficit = r.get(5) + 1;
    let crc = r.flag();
    let blocks = r.get(7) as usize + 1;
    let frame_bytes = r.get(14) as usize + 1;
    let amode = r.get(6) as u8;
    let rate = SAMPLE_RATES[r.get(4) as usize];
    let rate_code = r.get(5);
    r.skip(1); // reserved (once "embedded downmix")
    let drc = r.flag();
    r.skip(1 + 1 + 1 + 3 + 1); // time stamp, aux data, HDCD, extension type, extension present
    let sync_ssf = r.flag();
    let lfe = r.get(2) as u8;
    let predictor_history = r.flag();
    if crc {
        r.skip(16);
    }
    let perfect_filter = r.flag();
    r.skip(4 + 2); // encoder version, copy history
    let pcm_res = r.get(3);
    let sumdiff_front = r.flag();
    let sumdiff_surround = r.flag();
    r.skip(4); // dialog normalisation
    let ok = deficit == 32
        && blocks.is_multiple_of(SSF_SAMPLES)
        && frame_bytes >= MIN_FRAME_BYTES
        && (amode as usize) < AMODE_CHANNELS.len()
        && rate != 0
        && lfe != 3
        && !matches!(pcm_res, 4 | 7);
    ok.then_some(Header {
        frame_bytes,
        blocks,
        sample_rate: rate,
        amode,
        lfe,
        crc,
        drc,
        sync_ssf,
        predictor_history,
        perfect_filter,
        lossless: rate_code == 31,
        sumdiff_front,
        sumdiff_surround,
        bits: r.pos,
    })
}

// ---------------------------------------------------------------------------------------------
// Packings
// ---------------------------------------------------------------------------------------------

/// How a stream's bits sit in its bytes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Packing {
    /// 16-bit words, big-endian (`7F FE 80 01`): the plain form, what `.dts` files hold.
    Be16,
    /// 16-bit words, little-endian (`FE 7F 01 80`).
    Le16,
    /// 14 bits in every big-endian 16-bit word (`1F FF E8 00 07 Fx`).
    Be14,
    /// 14 bits in every little-endian 16-bit word (`FF 1F 00 E8 Fx 07`): DTS-CD.
    Le14,
}

impl Packing {
    /// The packing whose sync word `b` starts with.
    pub fn at(b: &[u8]) -> Option<Packing> {
        match b {
            [0x7f, 0xfe, 0x80, 0x01, ..] => Some(Packing::Be16),
            [0xfe, 0x7f, 0x01, 0x80, ..] => Some(Packing::Le16),
            // (The third word: 0x07F, or 0x05F in a termination frame.)
            [0x1f, 0xff, 0xe8, 0x00, 0x07 | 0x05, x, ..] if x & 0xf0 == 0xf0 => Some(Packing::Be14),
            [0xff, 0x1f, 0x00, 0xe8, x, 0x07 | 0x05, ..] if x & 0xf0 == 0xf0 => Some(Packing::Le14),
            _ => None,
        }
    }

    fn fourteen(self) -> bool {
        matches!(self, Packing::Be14 | Packing::Le14)
    }

    /// Bytes `plain` bytes of the plain form take in this packing (little-endian 16-bit words:
    /// whole ones, an odd frame's last byte in the second half of one).
    pub fn packed_len(self, plain: usize) -> usize {
        match self {
            Packing::Be16 => plain,
            Packing::Le16 => plain.next_multiple_of(2),
            Packing::Be14 | Packing::Le14 => (plain * 8).div_ceil(14) * 2,
        }
    }

    /// The plain big-endian form of `src` (the plain form itself: every byte; else whole
    /// words, and for 14 bits as many whole bytes as they hold).
    pub fn unpack(self, src: &[u8], out: &mut Vec<u8>) {
        out.clear();
        if self == Packing::Be16 {
            out.extend_from_slice(src);
            return;
        }
        let words = src.as_chunks::<2>().0.iter().map(|&w| match self {
            Packing::Be16 | Packing::Be14 => u16::from_be_bytes(w),
            Packing::Le16 | Packing::Le14 => u16::from_le_bytes(w),
        });
        if !self.fourteen() {
            out.extend(words.flat_map(u16::to_be_bytes));
            return;
        }
        let (mut acc, mut n) = (0u32, 0);
        for w in words {
            acc = acc << 14 | (w & 0x3fff) as u32;
            n += 14;
            while n >= 8 {
                n -= 8;
                out.push((acc >> n) as u8);
            }
            acc &= (1 << n) - 1;
        }
    }
}

// ---------------------------------------------------------------------------------------------
// Decoder
// ---------------------------------------------------------------------------------------------

/// Why a frame didn't decode (it then plays as silence).
pub type Error = &'static str;

/// A channel's coding parameters, from the frame's coding header.
#[derive(Clone, Copy, Default)]
struct Coding {
    subbands: usize,
    vq_start: usize,
    joint: usize,
    tmode_sel: usize,
    scale_sel: u32,
    abits_sel: u32,
    quant_sel: [u32; 10],
    /// Scale factor adjustment per bit allocation 1 to 10 (units of 2^-22).
    adj: [u32; 10],
}

/// Decodes core frames one after the other: the ADPCM predictors, the filter banks and the
/// LFE interpolation carry on from one frame into the next.
pub struct Decoder {
    /// Per channel and subband: the last [`ADPCM_COEFFS`] samples of the frame before, then
    /// this frame's.
    subband: Vec<[[f32; ADPCM_COEFFS + MAX_BLOCKS]; SUBBANDS]>,
    /// Per channel: the filter bank's history (a ring the inverse transform writes into, at
    /// `qmf_at`) and its overlap.
    qmf: Vec<([f32; 1024], usize, [f32; 32])>,
    /// The LFE samples before this frame's, then this frame's.
    lfe: [f32; LFE_HISTORY + MAX_BLOCKS / 2],
    /// The inverse DCT the filter bank runs (FFmpeg's half-length inverse MDCT of 64).
    cos: Box<[[f32; 32]; 32]>,
    /// The layout the state is for: a change starts afresh.
    shape: Option<(u8, u8)>,
}

impl Default for Decoder {
    fn default() -> Self {
        Self::new()
    }
}

/// From the filter bank's output to PCM at full scale ±1 (the LFE filter's coefficients have
/// it built in).
const PCM_SCALE: f32 = 1.0 / (1 << 17) as f32;

impl Decoder {
    pub fn new() -> Self {
        let mut cos = Box::new([[0f32; 32]; 32]);
        for (n, row) in cos.iter_mut().enumerate() {
            for (k, c) in row.iter_mut().enumerate() {
                *c = -(std::f64::consts::PI / 32.0 * (n as f64 + 32.5) * (k as f64 + 0.5)).cos() as f32;
            }
        }
        Self {
            subband: vec![[[0.0; ADPCM_COEFFS + MAX_BLOCKS]; SUBBANDS]; MAX_CHANNELS],
            qmf: vec![([0.0; 1024], 0, [0.0; 32]); MAX_CHANNELS],
            lfe: [0.0; LFE_HISTORY + MAX_BLOCKS / 2],
            cos,
            shape: None,
        }
    }

    /// Forget everything carried over (after a seek or a broken frame).
    pub fn reset(&mut self) {
        for ch in self.subband.iter_mut() {
            for band in ch.iter_mut() {
                band.fill(0.0);
            }
        }
        for q in self.qmf.iter_mut() {
            *q = ([0.0; 1024], 0, [0.0; 32]);
        }
        self.lfe.fill(0.0);
    }

    /// Decode one frame (`frame`: its plain big-endian bytes), appending its samples to `out`
    /// interleaved in [`Header::layout`] order, full scale ±1. On an error nothing is
    /// appended and the state starts afresh.
    pub fn decode(&mut self, frame: &[u8], out: &mut Vec<f32>) -> Result<Header, Error> {
        let h = parse_header(frame).ok_or("not a DTS core frame")?;
        if self.shape != Some((h.amode, h.lfe)) {
            self.reset();
            self.shape = Some((h.amode, h.lfe));
        }
        let frame = &frame[..h.frame_bytes.min(frame.len())];
        match self.frame(&h, frame) {
            Ok(()) => {
                self.synthesize(&h, out);
                Ok(h)
            }
            Err(e) => {
                self.reset();
                Err(e)
            }
        }
    }

    /// Read the frame's audio into the subband samples (and LFE samples).
    #[allow(clippy::needless_range_loop)] // fields per channel and band, in the stream's order
    fn frame(&mut self, h: &Header, frame: &[u8]) -> Result<(), Error> {
        let mut b = Bits::new(frame);
        b.skip(h.bits);
        let books = &*BOOKS;

        // Coding header.
        let subframes = b.get(4) as usize + 1;
        let nch = b.get(3) as usize + 1;
        if nch != AMODE_CHANNELS[h.amode as usize] {
            return Err("channel count doesn't match the arrangement");
        }
        let mut c = [Coding::default(); MAX_CHANNELS];
        for ch in c.iter_mut().take(nch) {
            ch.subbands = b.get(5) as usize + 2;
            if ch.subbands > SUBBANDS {
                return Err("too many subbands");
            }
        }
        for ch in c.iter_mut().take(nch) {
            // (Past the active subbands too: then there are no VQ bands, and the bands up to
            // it are read and dropped.)
            ch.vq_start = b.get(5) as usize + 1;
        }
        for ch in c.iter_mut().take(nch) {
            ch.joint = b.get(3) as usize;
            if ch.joint > nch {
                return Err("joint intensity from a channel that isn't there");
            }
        }
        for ch in c.iter_mut().take(nch) {
            ch.tmode_sel = b.get(2) as usize;
        }
        for ch in c.iter_mut().take(nch) {
            ch.scale_sel = b.get(3);
            if ch.scale_sel == 7 {
                return Err("invalid scale factor book");
            }
        }
        for ch in c.iter_mut().take(nch) {
            ch.abits_sel = b.get(3);
            if ch.abits_sel == 7 {
                return Err("invalid bit allocation book");
            }
        }
        for n in 0..10 {
            for ch in c.iter_mut().take(nch) {
                ch.quant_sel[n] = b.get(QUANT_SEL_BITS[n]);
            }
        }
        for n in 0..10 {
            for ch in c.iter_mut().take(nch) {
                ch.adj[n] = if ch.quant_sel[n] < QUANT_GROUP[n] { t::SCALE_FACTOR_ADJ[b.get(2) as usize] } else { 1 << 22 };
            }
        }
        if h.crc {
            b.skip(16);
        }

        if !h.predictor_history {
            for ch in self.subband.iter_mut() {
                for band in ch.iter_mut() {
                    band[..ADPCM_COEFFS].fill(0.0);
                }
            }
        }
        let step_table = if h.lossless { &t::LOSSLESS_QUANT } else { &t::LOSSY_QUANT };
        let mut pos = 0; // subband samples so far
        let mut lfe_pos = LFE_HISTORY;
        for _ in 0..subframes {
            // Subframe header.
            let ssfs = b.get(2) as usize + 1;
            b.skip(3); // partial subsubframe count
            let mut pmode = [[false; SUBBANDS]; MAX_CHANNELS];
            let mut pvq = [[0usize; SUBBANDS]; MAX_CHANNELS];
            for ch in 0..nch {
                for band in 0..c[ch].subbands {
                    pmode[ch][band] = b.flag();
                }
            }
            for ch in 0..nch {
                for band in 0..c[ch].subbands {
                    if pmode[ch][band] {
                        pvq[ch][band] = b.get(12) as usize;
                    }
                }
            }
            let mut abits = [[0u32; SUBBANDS]; MAX_CHANNELS];
            for ch in 0..nch {
                let sel = c[ch].abits_sel;
                for band in 0..c[ch].vq_start {
                    let a = if sel < 5 { books[ABITS_BOOKS + sel as usize].read(&mut b) as u32 } else { b.get(sel - 1) };
                    if a > ABITS_MAX {
                        return Err("invalid bit allocation");
                    }
                    abits[ch][band] = a;
                }
            }
            let mut tmode = [[0usize; SUBBANDS]; MAX_CHANNELS];
            if ssfs > 1 {
                for ch in 0..nch {
                    for band in 0..c[ch].vq_start {
                        if abits[ch][band] > 0 {
                            tmode[ch][band] = books[TMODE_BOOKS + c[ch].tmode_sel].read(&mut b) as usize;
                        }
                    }
                }
            }
            let mut scales = [[[0u32; 2]; SUBBANDS]; MAX_CHANNELS];
            for ch in 0..nch {
                let sel = c[ch].scale_sel;
                let mut index = 0;
                for band in 0..c[ch].vq_start {
                    if abits[ch][band] > 0 {
                        scales[ch][band][0] = scale(&mut b, &mut index, sel)?;
                        if tmode[ch][band] > 0 {
                            scales[ch][band][1] = scale(&mut b, &mut index, sel)?;
                        }
                    }
                }
                for band in c[ch].vq_start..c[ch].subbands {
                    scales[ch][band][0] = scale(&mut b, &mut index, sel)?;
                }
            }
            let mut joint_sel = [0u32; MAX_CHANNELS];
            for ch in 0..nch {
                if c[ch].joint > 0 {
                    joint_sel[ch] = b.get(3);
                    if joint_sel[ch] == 7 {
                        return Err("invalid joint scale book");
                    }
                }
            }
            let mut joint_scales = [[0f32; SUBBANDS]; MAX_CHANNELS];
            for ch in 0..nch {
                if c[ch].joint > 0 {
                    let src = c[ch].joint - 1;
                    for band in c[ch].subbands..c[src].subbands {
                        let sel = joint_sel[ch];
                        let i = if sel < 5 { books[SCALE_BOOKS + sel as usize].read(&mut b) } else { b.get(sel + 1) as i32 } + 64;
                        let f = t::JOINT_SCALE_FACTORS.get(i as usize).ok_or("invalid joint scale factor")?;
                        joint_scales[ch][band] = *f as f32 / (1 << 17) as f32;
                    }
                }
            }
            if h.drc {
                b.skip(8);
            }
            if h.crc {
                b.skip(16);
            }

            // Audio.
            let n = ssfs * SSF_SAMPLES;
            if pos + n > h.blocks {
                return Err("more subband samples than the frame has");
            }
            let at = ADPCM_COEFFS + pos;
            for ch in 0..nch {
                for band in c[ch].vq_start..c[ch].subbands {
                    let v = &t::HIGH_FREQ_VQ[b.get(10) as usize];
                    let s = scales[ch][band][0] as f32 / 16.0;
                    for (j, x) in self.subband[ch][band][at..at + n].iter_mut().enumerate() {
                        *x = clip23(v[j] as f32 * s);
                    }
                }
            }
            if h.lfe != 0 {
                let count = 2 * h.lfe as usize * ssfs;
                if lfe_pos + count > self.lfe.len() {
                    return Err("too many LFE samples");
                }
                let start = lfe_pos;
                for _ in 0..count {
                    self.lfe[lfe_pos] = b.get_signed(8) as f32;
                    lfe_pos += 1;
                }
                let s = *t::SCALE_FACTOR_QUANT7.get(b.get(8) as usize).ok_or("invalid LFE scale factor")? as f32 * 0.035;
                for x in &mut self.lfe[start..lfe_pos] {
                    *x = clip23(*x * s);
                }
            }
            let mut q = [0i32; SSF_SAMPLES];
            for ssf in 0..ssfs {
                for ch in 0..nch {
                    for band in 0..c[ch].vq_start {
                        let a = abits[ch][band];
                        let huffman = quant_indexes(&mut b, &c[ch], a, &mut q)?;
                        let mut s = scales[ch][band][(tmode[ch][band] > 0 && ssf >= tmode[ch][band]) as usize] as f64;
                        if huffman {
                            s = clip23((c[ch].adj[a as usize - 1] as f64 * s / (1 << 22) as f64).floor() as f32) as f64;
                        }
                        let step = step_table[a as usize] as f64 * s / (1 << 22) as f64;
                        let o = at + ssf * SSF_SAMPLES;
                        for (x, &v) in self.subband[ch][band][o..o + SSF_SAMPLES].iter_mut().zip(&q) {
                            *x = clip23((v as f64 * step) as f32);
                        }
                    }
                    if b.overrun() {
                        return Err("frame cut short");
                    }
                }
                if (ssf == ssfs - 1 || h.sync_ssf) && b.get(16) != 0xffff {
                    return Err("lost sync inside the frame");
                }
            }
            // Inverse ADPCM, where the encoder predicted (VQ bands too).
            for ch in 0..nch {
                for band in 0..c[ch].subbands {
                    if !pmode[ch][band] {
                        continue;
                    }
                    let coef = t::ADPCM_VB[pvq[ch][band]].map(|v| v as f32 / 8192.0);
                    let s = &mut self.subband[ch][band];
                    for j in at..at + n {
                        let p = coef[0] * s[j - 1] + coef[1] * s[j - 2] + coef[2] * s[j - 3] + coef[3] * s[j - 4];
                        s[j] = clip23(s[j] + clip23(p));
                    }
                }
            }
            // Joint intensity: bands a channel takes from another, scaled.
            for ch in 0..nch {
                if c[ch].joint == 0 {
                    continue;
                }
                let src = c[ch].joint - 1;
                for band in c[ch].subbands..c[src].subbands {
                    let f = joint_scales[ch][band];
                    for j in at..at + n {
                        self.subband[ch][band][j] = clip23(self.subband[src][band][j] * f);
                    }
                }
            }
            pos += n;
        }
        if b.overrun() {
            return Err("frame cut short");
        }

        // Subband samples the subframes left out, and bands nothing was coded in, are silent.
        for ch in 0..nch {
            let active = if c[ch].joint > 0 { c[ch].subbands.max(c[c[ch].joint - 1].subbands) } else { c[ch].subbands };
            for (band, s) in self.subband[ch].iter_mut().enumerate() {
                if band < active {
                    s[ADPCM_COEFFS + pos..ADPCM_COEFFS + h.blocks].fill(0.0);
                } else {
                    s.fill(0.0);
                }
            }
        }
        if h.lfe != 0 {
            let want = LFE_HISTORY + h.blocks / (4 / h.lfe as usize);
            if lfe_pos < want {
                self.lfe[lfe_pos..want].fill(0.0);
            }
        }
        Ok(())
    }

    /// Run the filter banks over the frame read in and append the PCM.
    #[allow(clippy::needless_range_loop)] // interleaving planes
    fn synthesize(&mut self, h: &Header, out: &mut Vec<f32>) {
        let nch = AMODE_CHANNELS[h.amode as usize];
        let samples = h.samples();
        let window = if h.perfect_filter { &t::FIR_32BANDS_PERFECT } else { &t::FIR_32BANDS_NONPERFECT };
        // Planar first: primaries in stream order, then the LFE.
        let mut planes = vec![vec![0f32; samples]; nch + (h.lfe != 0) as usize];
        for (ch, plane) in planes.iter_mut().enumerate().take(nch) {
            let (hist, at, overlap) = &mut self.qmf[ch];
            let mut input = [0f32; SUBBANDS];
            for (j, pcm) in plane.as_chunks_mut::<SUBBANDS>().0.iter_mut().enumerate() {
                for (i, x) in input.iter_mut().enumerate() {
                    let v = self.subband[ch][i][ADPCM_COEFFS + j];
                    // (FFmpeg's sign pattern, which its inverse transform expects.)
                    *x = if (i.wrapping_sub(1)) & 2 != 0 { -v } else { v };
                }
                synth(&self.cos, hist, at, overlap, window, &input, pcm);
            }
        }
        // The ADPCM history for the next frame: this frame's last samples.
        for ch in self.subband.iter_mut().take(nch) {
            for s in ch.iter_mut() {
                s.copy_within(h.blocks..h.blocks + ADPCM_COEFFS, 0);
            }
        }
        if h.lfe != 0 {
            let plane = &mut planes[nch];
            let (factor, taps, coeff) = if h.lfe == 1 { (128, 4, &t::LFE_FIR_128) } else { (64, 8, &t::LFE_FIR_64) };
            let count = samples / factor;
            for i in 0..count {
                let now = LFE_HISTORY + i;
                for j in 0..factor / 2 {
                    let (mut a, mut b) = (0f32, 0f32);
                    for k in 0..taps {
                        let x = self.lfe[now - k];
                        a += coeff[j * taps + k] * x;
                        b += coeff[255 - j * taps - k] * x;
                    }
                    plane[i * factor + j] = a;
                    plane[i * factor + factor / 2 + j] = b;
                }
            }
            self.lfe.copy_within(count..count + LFE_HISTORY, 0);
        }
        // Sum/difference coded pairs.
        let butterfly = |planes: &mut Vec<Vec<f32>>, l: usize, r: usize| {
            let (a, b) = planes.split_at_mut(r);
            for (x, y) in a[l].iter_mut().zip(b[0].iter_mut()) {
                (*x, *y) = (*x + *y, *x - *y);
            }
        };
        let front = match h.amode {
            2..=4 | 6 | 8 => Some((0, 1)),
            5 | 7 | 9 => Some((1, 2)),
            _ => None,
        };
        if let Some((l, r)) = front
            && ((h.sumdiff_front && h.amode > 0) || h.amode == 3)
        {
            butterfly(&mut planes, l, r);
        }
        if h.sumdiff_surround && h.amode >= 8 {
            let at = if h.amode == 8 { 2 } else { 3 };
            butterfly(&mut planes, at, at + 1);
        }
        // Interleave in layout order: the stream has the centre first (C L R) where there is
        // one, the layout puts it after the pair.
        let order: &[usize] = match h.amode {
            5 | 7 | 9 => &[1, 2, 0, 3, 4],
            _ => &[0, 1, 2, 3, 4],
        };
        let mut order: Vec<usize> = order.iter().copied().filter(|&i| i < nch).collect();
        if h.lfe != 0 {
            let at = h.layout().iter().position(|&s| s == Speaker::Lfe).unwrap_or(order.len());
            order.insert(at, nch);
        }
        out.reserve(samples * order.len());
        for i in 0..samples {
            out.extend(order.iter().map(|&p| planes[p][i]));
        }
    }
}

fn clip23(x: f32) -> f32 {
    x.clamp(-8_388_608.0, 8_388_607.0)
}

/// One scale factor: a Huffman-coded difference from the last, or the index itself.
fn scale(b: &mut Bits, index: &mut i32, sel: u32) -> Result<u32, Error> {
    let table: &[u32] = if sel > 5 { &t::SCALE_FACTOR_QUANT7 } else { &t::SCALE_FACTOR_QUANT6 };
    if sel < 5 {
        *index += BOOKS[SCALE_BOOKS + sel as usize].read(b);
    } else {
        *index = b.get(sel + 1) as i32;
    }
    table.get(*index as usize).copied().ok_or("invalid scale factor")
}

/// One subsubframe's quantization indexes of a subband with `abits` allocated. True when they
/// were Huffman coded (their scale factor is then adjusted).
fn quant_indexes(b: &mut Bits, c: &Coding, abits: u32, q: &mut [i32; SSF_SAMPLES]) -> Result<bool, Error> {
    if abits == 0 {
        q.fill(0);
        return Ok(false);
    }
    if abits <= 10 {
        let n = abits as usize - 1;
        let sel = c.quant_sel[n];
        if sel < QUANT_GROUP[n] {
            let book = &BOOKS[QUANT_BOOKS[n] + sel as usize];
            for v in q.iter_mut() {
                *v = book.read(b);
            }
            return Ok(true);
        }
        if abits <= 7 {
            let levels = BLOCK_LEVELS[n];
            for half in q.as_chunks_mut::<4>().0 {
                let mut code = b.get(BLOCK_CODE_BITS[n]) as i32;
                for v in half.iter_mut() {
                    *v = code % levels - (levels - 1) / 2;
                    code /= levels;
                }
                if code != 0 {
                    return Err("invalid block code");
                }
            }
            return Ok(false);
        }
    }
    for v in q.iter_mut() {
        *v = b.get_signed(abits - 3);
    }
    Ok(false)
}

/// One step of the 32-band synthesis filter bank (FFmpeg's `synth_filter_float`): 32 subband
/// samples in, 32 PCM samples out.
fn synth(cos: &[[f32; 32]; 32], hist: &mut [f32; 1024], at: &mut usize, overlap: &mut [f32; 32], window: &[f32; 512], input: &[f32; 32], out: &mut [f32]) {
    let off = *at;
    for (n, row) in cos.iter().enumerate() {
        hist[off + n] = row.iter().zip(input).map(|(c, x)| c * x).sum();
    }
    let buf = &hist[off..];
    for i in 0..16 {
        let (mut a, mut b, mut c, mut d) = (overlap[i], overlap[i + 16], 0f32, 0f32);
        let mut j = 0;
        while j < 512 - off {
            a -= window[i + j] * buf[15 - i + j];
            b += window[i + j + 16] * buf[i + j];
            c += window[i + j + 32] * buf[16 + i + j];
            d += window[i + j + 48] * buf[31 - i + j];
            j += 64;
        }
        while j < 512 {
            a -= window[i + j] * hist[15 - i + j + off - 512];
            b += window[i + j + 16] * hist[i + j + off - 512];
            c += window[i + j + 32] * hist[16 + i + j + off - 512];
            d += window[i + j + 48] * hist[31 - i + j + off - 512];
            j += 64;
        }
        out[i] = a * PCM_SCALE;
        out[i + 16] = b * PCM_SCALE;
        overlap[i] = c;
        overlap[i + 16] = d;
    }
    *at = (off + 512 - 32) & 511;
}

// ---------------------------------------------------------------------------------------------
// Framing
// ---------------------------------------------------------------------------------------------

/// A frame [`Framer`] found.
pub struct Frame<'a> {
    /// Where its sync word is in the stream.
    pub offset: u64,
    /// Its bytes in the stream.
    pub packed_len: usize,
    pub packing: Packing,
    pub header: Header,
    /// Its plain big-endian form, for [`Decoder::decode`].
    pub plain: &'a [u8],
}

/// Finds the frames of a stream fed to it in pieces, in whichever packing it comes in. After
/// a frame it looks for the next one right where the frame ends (so a sync word's pattern
/// inside a frame's audio is never taken for one), and from there on if it isn't there.
#[derive(Default)]
pub struct Framer {
    buf: Vec<u8>,
    /// Where `buf` starts in the stream.
    base: u64,
    /// Where to look for the next frame from.
    next: u64,
    /// Only frames in this packing (a stream keeps to one).
    packing: Option<Packing>,
    /// A frame turned up.
    found: bool,
    plain: Vec<u8>,
}

/// Packed bytes that hold a header's 16 plain bytes in any packing.
const HEAD_PACKED: usize = 20;

impl Framer {
    /// Start at `offset` in the stream (where the first byte pushed is), looking for frames in
    /// `packing` (None: any).
    pub fn at(offset: u64, packing: Option<Packing>) -> Self {
        Self { base: offset, next: offset, packing, ..Self::default() }
    }

    pub fn push(&mut self, bytes: &[u8]) {
        self.buf.extend_from_slice(bytes);
    }

    /// Whether a frame turned up yet.
    pub fn found(&self) -> bool {
        self.found
    }

    /// The next whole frame, or None until more of the stream comes.
    pub fn next_frame(&mut self) -> Option<Frame<'_>> {
        // What lies before where the next frame can start is done with: dropped once it is
        // half the buffer (not after every frame, which would be quadratic in a long stream
        // pushed at once).
        let done = (self.next.saturating_sub(self.base) as usize).min(self.buf.len());
        let mut from = done;
        if done > 0 && done >= self.buf.len() / 2 {
            self.buf.drain(..done);
            self.base += done as u64;
            from = 0;
        }
        loop {
            let packing = self.packing;
            let found = (from..self.buf.len().saturating_sub(5)).find(|&i| Packing::at(&self.buf[i..]).is_some_and(|p| packing.is_none_or(|q| q == p)));
            let Some(i) = found else {
                // Keep only what a sync word could still start in.
                let keep = self.buf.len().saturating_sub(5).max(from).min(self.buf.len());
                self.buf.drain(..keep);
                self.base += keep as u64;
                self.next = self.base;
                return None;
            };
            if self.buf.len() < i + HEAD_PACKED {
                self.next = self.base + i as u64;
                return None;
            }
            let packing = Packing::at(&self.buf[i..])?;
            packing.unpack(&self.buf[i..i + HEAD_PACKED], &mut self.plain);
            let Some(header) = parse_header(&self.plain) else {
                from = i + 1;
                continue;
            };
            let len = packing.packed_len(header.frame_bytes);
            if self.buf.len() < i + len {
                self.next = self.base + i as u64;
                return None;
            }
            packing.unpack(&self.buf[i..i + len], &mut self.plain);
            self.found = true;
            let offset = self.base + i as u64;
            self.next = offset + len as u64;
            return Some(Frame { offset, packed_len: len, packing, header, plain: &self.plain });
        }
    }
}

/// A stream decoded on the fly, each frame's PCM at the frame's own place ([`Clock`]). Before
/// the first frame, between frames (a gap, a damaged stretch) and for a frame that doesn't
/// decode: silence. So the output keeps time with the stream, whatever is in it.
///
/// One call puts out at most [`MAX_OUT`] samples per channel (and the rest of a frame): a long
/// gap's silence, which a damaged stretch of a file can make as long as the file, comes over
/// several calls ([`Self::pending`]), so the caller's window keeps the memory in bounds.
pub struct Stream {
    framer: Framer,
    decoder: Decoder,
    channels: usize,
    clock: Clock,
    /// Samples per channel accounted for so far (counting from the clock's start): put out,
    /// or owed in `owed` and `held`.
    written: u64,
    pcm: Vec<f32>,
    /// Silence still to put out, before `held`.
    owed: u64,
    /// A decoded frame's PCM waiting behind `owed`.
    held: Vec<f32>,
    /// The framer may still hold whole frames.
    more: bool,
}

/// Where [`Stream`] puts each frame's PCM.
#[derive(Clone, Copy)]
enum Clock {
    /// By the frame's place in the stream: the frame at byte `offset` starts at sample
    /// `(offset - origin) × samples / bytes`. PCM carrying DTS, every byte of which is a fixed
    /// share of a sample.
    Bytes { origin: u64, samples: u64, bytes: u64 },
    /// Right after the frame before. A `.dts` file: its frames can differ in size and have
    /// other data between them (a DTS-HD extension), so their bytes don't tell the time.
    Frames,
}

/// Most samples per channel [`Stream`] puts out in one call (besides the rest of a frame).
pub const MAX_OUT: u64 = 1 << 15;

impl Stream {
    /// A stream in `packing` decoding to `channels` channels, whose byte `origin` is its
    /// sample 0 and whose `bytes` bytes hold `samples` samples per channel.
    pub fn new(packing: Packing, channels: usize, origin: u64, samples: u64, bytes: u64) -> Self {
        Self::with(packing, channels, origin, Clock::Bytes { origin, samples, bytes: bytes.max(1) })
    }

    /// A stream in `packing` decoding to `channels` channels, each frame's PCM right after the
    /// last's (from sample 0 at byte `origin`).
    pub fn framed(packing: Packing, channels: usize, origin: u64) -> Self {
        Self::with(packing, channels, origin, Clock::Frames)
    }

    fn with(packing: Packing, channels: usize, origin: u64, clock: Clock) -> Self {
        Self {
            framer: Framer::at(origin, Some(packing)),
            decoder: Decoder::new(),
            channels,
            clock,
            written: 0,
            pcm: Vec::new(),
            owed: 0,
            held: Vec::new(),
            more: false,
        }
    }

    /// Fed from byte `offset` on (a seek), writing from `sample` on.
    pub fn starting(mut self, offset: u64, sample: u64) -> Self {
        self.framer = Framer::at(offset, self.framer.packing);
        self.written = sample;
        self
    }

    /// Feed more of the stream (none: go on with what is [`pending`](Self::pending)); the PCM
    /// of the frames it completes is appended to `out`, interleaved, [`MAX_OUT`] at a time.
    pub fn feed(&mut self, bytes: &[u8], out: &mut Vec<f32>) {
        if !bytes.is_empty() {
            self.framer.push(bytes);
            self.more = true;
        }
        self.pump(out);
    }

    /// Whether more is ready to come out without more of the stream: call [`feed`](Self::feed)
    /// with nothing until it isn't.
    pub fn pending(&self) -> bool {
        self.owed > 0 || !self.held.is_empty() || self.more
    }

    fn pump(&mut self, out: &mut Vec<f32>) {
        let ch = self.channels;
        let mut put = 0u64;
        loop {
            let room = MAX_OUT.saturating_sub(put);
            if room == 0 {
                return;
            }
            if self.owed > 0 {
                let k = self.owed.min(room);
                out.resize(out.len() + k as usize * ch, 0.0);
                self.owed -= k;
                put += k;
                continue;
            }
            if !self.held.is_empty() {
                out.extend_from_slice(&self.held);
                put += (self.held.len() / ch) as u64;
                self.held.clear();
                continue;
            }
            if !self.more {
                return;
            }
            let Some(f) = self.framer.next_frame() else {
                self.more = false;
                return;
            };
            let at = match self.clock {
                Clock::Bytes { origin, samples, bytes } => f.offset.saturating_sub(origin) * samples / bytes,
                Clock::Frames => self.written,
            };
            let n = f.header.samples();
            self.pcm.clear();
            let ok = f.header.channels() == ch && self.decoder.decode(f.plain, &mut self.pcm).is_ok();
            if !ok {
                self.pcm.clear();
                self.pcm.resize(n * ch, 0.0);
            }
            if at > self.written {
                self.owed = at - self.written;
                self.written = at;
            }
            let skip = (self.written - at).min(n as u64) as usize;
            self.held.extend_from_slice(&self.pcm[skip * ch..]);
            self.written += (n - skip) as u64;
        }
    }

    /// Silence up to sample `end`, where the stream ends (nothing if the output is there); like
    /// [`feed`](Self::feed), [`MAX_OUT`] at a time while [`pending`](Self::pending).
    pub fn finish(&mut self, end: u64, out: &mut Vec<f32>) {
        if end > self.written {
            self.owed += end - self.written;
            self.written = end;
        }
        self.pump(out);
    }
}

// ---------------------------------------------------------------------------------------------
// DTS in PCM
// ---------------------------------------------------------------------------------------------

/// What [`Sniffer`] makes of the PCM it was given.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Verdict {
    /// More, please.
    Undecided,
    /// Music, or anything else that isn't DTS.
    Pcm,
    /// DTS, framed and decoding like this.
    Dts(Packing, Header),
}

/// Frames in a row PCM must show, each where the one before ends or one frame's time of PCM
/// after where it starts, all alike and all decoding cleanly (every subsubframe ends on a
/// 16-bit check word), before it counts as DTS. Chance doesn't do that: a sync word's 32 bits
/// turn up in music now and then, a chain of valid frames never.
const CHAIN: usize = 6;
/// 16-bit samples of sound (after any leading digital silence) to find a frame in. DTS in PCM
/// has one every 2048 samples at most (1024 per channel, as on a CD).
const FIND_WITHIN: u64 = 1 << 13;
/// How long to keep looking once one turned up (a chain of the longest frames, and some).
const CHAIN_WITHIN: u64 = 1 << 17;
/// Leading digital silence to look past (16-bit samples: about 47 s of CD audio, past a long
/// pregap or hidden-track gap ripped into the track). Only a file that starts this silent
/// is read this far before it plays.
const SILENCE_WITHIN: u64 = 1 << 22;

/// Tells DTS hidden in 16-bit PCM (DTS-CD, DTS-WAV) from music, by its frames: fed the PCM
/// from the start, a few thousand samples at a time, it makes up its mind within a fraction of
/// a second of sound.
///
/// The frames come back to back (a DTS-CD), or one to a stretch of PCM as long as the frame
/// plays (IEC 61937, what a DVD player sends over S/PDIF: a burst preamble, the frame, then
/// zeros).
pub struct Sniffer {
    framer: Framer,
    decoder: Decoder,
    pcm: Vec<f32>,
    bytes: Vec<u8>,
    /// 16-bit samples seen, and where the first that isn't zero was.
    seen: u64,
    sound: Option<u64>,
    /// The current chain of frames: how long, where the next must start (right after the last,
    /// or a frame's time of stereo PCM after it), what they're like.
    chain: usize,
    expect: [u64; 2],
    like: Option<(Packing, Header)>,
    verdict: Verdict,
}

impl Default for Sniffer {
    fn default() -> Self {
        Self::new()
    }
}

impl Sniffer {
    pub fn new() -> Self {
        Self { framer: Framer::default(), decoder: Decoder::new(), pcm: Vec::new(), bytes: Vec::new(), seen: 0, sound: None, chain: 0, expect: [0; 2], like: None, verdict: Verdict::Undecided }
    }

    /// Feed the next interleaved 16-bit samples, in the order the file has them.
    pub fn feed(&mut self, samples: &[i16]) -> Verdict {
        if self.verdict != Verdict::Undecided {
            return self.verdict;
        }
        if self.sound.is_none()
            && let Some(i) = samples.iter().position(|&s| s != 0)
        {
            self.sound = Some(self.seen + i as u64);
        }
        self.seen += samples.len() as u64;
        self.bytes.clear();
        self.bytes.extend(samples.iter().flat_map(|s| s.to_le_bytes()));
        self.framer.push(&self.bytes);
        while let Some(f) = self.framer.next_frame() {
            let like = (f.packing, f.header);
            let follows = self.like.is_some_and(|(p, h)| p == f.packing && h.alike(&f.header)) && self.expect.contains(&f.offset);
            if !follows {
                self.decoder.reset();
            }
            self.pcm.clear();
            if self.decoder.decode(f.plain, &mut self.pcm).is_err() {
                self.chain = 0;
                self.like = None;
                continue;
            }
            self.chain = if follows { self.chain + 1 } else { 1 };
            self.like = Some(like);
            self.expect = [f.offset + f.packed_len as u64, f.offset + f.header.samples() as u64 * 4];
            if self.chain >= CHAIN {
                self.verdict = Verdict::Dts(f.packing, f.header);
                return self.verdict;
            }
        }
        let heard = match self.sound {
            Some(at) => self.seen - at,
            None if self.seen > SILENCE_WITHIN => u64::MAX,
            None => 0,
        };
        if heard > CHAIN_WITHIN || (heard > FIND_WITHIN && !self.framer.found()) {
            self.verdict = Verdict::Pcm;
        }
        self.verdict
    }

    /// The PCM ended: what it is, as far as it went.
    pub fn end(&mut self) -> Verdict {
        if self.verdict == Verdict::Undecided {
            self.verdict = Verdict::Pcm;
        }
        self.verdict
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use std::f64::consts::PI;

    use super::*;

    /// MSB-first writer, the other side of [`Bits`].
    struct Writer {
        bytes: Vec<u8>,
        acc: u64,
        n: u32,
    }

    impl Writer {
        fn new() -> Self {
            Self { bytes: Vec::new(), acc: 0, n: 0 }
        }

        fn put(&mut self, v: i64, bits: u32) {
            self.acc = self.acc << bits | (v as u64 & ((1u64 << bits) - 1));
            self.n += bits;
            while self.n >= 8 {
                self.n -= 8;
                self.bytes.push((self.acc >> self.n) as u8);
            }
            self.acc &= (1 << self.n) - 1;
        }

        /// The bits written, padded with zeros to `len` bytes.
        fn into_frame(mut self, len: usize) -> Vec<u8> {
            if self.n > 0 {
                self.put(0, 8 - self.n);
            }
            assert!(self.bytes.len() <= len, "{} bytes don't fit in a frame of {len}", self.bytes.len());
            self.bytes.resize(len, 0);
            self.bytes
        }
    }

    /// What a synthetic stream is like.
    #[derive(Clone, Copy)]
    pub(crate) struct Shape {
        pub rate: u32,
        pub amode: u8,
        pub lfe: u8,
        /// Subband samples per frame: a multiple of 8, up to 32 (one subframe).
        pub blocks: usize,
        pub frame_bytes: usize,
    }

    /// 5.1 at `rate`, 1024 samples a frame: a DTS-CD's frames (3584 bytes, 4096 in 14 bits).
    pub(crate) const CD: Shape = Shape { rate: 44_100, amode: 9, lfe: 2, blocks: 32, frame_bytes: 3584 };

    /// The code of `value` in a Huffman book, and its length.
    fn code_of(book: &Book, value: i32) -> (i64, u32) {
        let i = book.values.iter().position(|&v| v as i32 == value).unwrap();
        let len = book.lens[i] as u32;
        ((book.codes[i] >> (32 - len)) as i64, len)
    }

    /// How a synthetic frame codes its subbands (the same in every channel).
    #[derive(Clone, Copy)]
    struct Bands {
        subbands: usize,
        /// The first VQ band as signalled (1 to 32: past `subbands`, there are none).
        vq_start: usize,
        /// Bands below `vq_start` with audio in them (a bit each).
        coded: u32,
        /// Bands with prediction (a bit each), all with this predictor.
        predict: u32,
        predictor: usize,
        /// The coded bands' scale factor index (7 bits).
        scale: i64,
        /// Their quantization indexes Huffman coded (in the first book of `abits` 1 to 10, the
        /// scale factor adjusted by this adjustment's index), or plain integers (`abits` past 7).
        abits: u32,
        huffman: Option<usize>,
    }

    /// Eight active subbands, the four lowest coded, no VQ, no prediction.
    const PLAIN: Bands = Bands { subbands: 8, vq_start: 8, coded: 0xf, predict: 0, predictor: 0, scale: 96, abits: 12, huffman: None };
    /// The VQ index and the scale factor index of a VQ band.
    fn vq_of(band: usize) -> (i64, i64) {
        ((5 + 37 * band as i64) % 1024, 80)
    }

    /// Frame `k` of a synthetic stream (plain form): tones in a few low subbands of every
    /// channel, a slow wave in the LFE. Coded the simple ways (plain integers, no prediction,
    /// no Huffman but for the transient mode), which the decoder reads like any other.
    pub(crate) fn frame(s: Shape, k: usize) -> Vec<u8> {
        frame_coded(s, k, PLAIN)
    }

    /// [`frame`] with its subbands coded as `bands` says.
    fn frame_coded(s: Shape, k: usize, bands: Bands) -> Vec<u8> {
        let rate_code = SAMPLE_RATES.iter().position(|&r| r == s.rate).unwrap() as i64;
        let nch = AMODE_CHANNELS[s.amode as usize];
        let ssfs = s.blocks / SSF_SAMPLES;
        let Bands { subbands, vq_start, coded, predict, predictor, scale, abits, huffman } = bands;
        assert!(if huffman.is_some() { (1..=10).contains(&abits) } else { abits > 7 });
        let is_coded = |band: usize| band < vq_start && coded >> band & 1 == 1;
        let mut w = Writer::new();
        // Header.
        w.put(0x7ffe_8001, 32);
        w.put(1, 1); // normal frame
        w.put(31, 5); // no deficit samples
        w.put(0, 1); // no CRC
        w.put(s.blocks as i64 - 1, 7);
        w.put(s.frame_bytes as i64 - 1, 14);
        w.put(s.amode as i64, 6);
        w.put(rate_code, 4);
        w.put(15, 5); // bit rate: 768 kbit/s
        w.put(0, 1 + 1 + 1 + 1 + 1 + 3 + 1); // reserved, DRC, time stamp, aux, HDCD, extension
        w.put(0, 1); // subsubframe sync only at the end of a subframe
        w.put(s.lfe as i64, 2);
        w.put(1, 1); // predictor history
        w.put(0, 1); // non-perfect filter
        w.put(7, 4); // encoder version
        w.put(0, 2); // copy history
        w.put(6, 3); // source: 24 bits
        w.put(0, 1 + 1 + 4); // no sum/difference, dialog normalisation
        // Coding header.
        w.put(0, 4); // one subframe
        w.put(nch as i64 - 1, 3);
        let each = |w: &mut Writer, v: i64, bits: u32| (0..nch).for_each(|_| w.put(v, bits));
        each(&mut w, subbands as i64 - 2, 5);
        each(&mut w, vq_start as i64 - 1, 5);
        each(&mut w, 0, 3); // no joint intensity
        each(&mut w, 0, 2); // transient mode book 0
        each(&mut w, 6, 3); // scale factors: 7-bit indexes
        each(&mut w, 6, 3); // bit allocations: 5-bit integers
        let book_of = |n: usize| huffman.filter(|_| n + 1 == abits as usize).map(|_| &BOOKS[QUANT_BOOKS[n]]);
        for n in 0..10 {
            let sel = if book_of(n).is_some() { 0 } else { QUANT_GROUP[n] as i64 }; // else no Huffman
            each(&mut w, sel, QUANT_SEL_BITS[n]);
        }
        for n in 0..10 {
            if let Some(adj) = huffman.filter(|_| book_of(n).is_some()) {
                each(&mut w, adj as i64, 2);
            }
        }
        // Subframe header.
        w.put(ssfs as i64 - 1, 2);
        w.put(0, 3);
        for _ in 0..nch {
            (0..subbands).for_each(|band| w.put((predict >> band & 1) as i64, 1));
        }
        for _ in 0..nch {
            (0..subbands).filter(|band| predict >> band & 1 == 1).for_each(|_| w.put(predictor as i64, 12));
        }
        for _ in 0..nch {
            for band in 0..vq_start {
                w.put(if is_coded(band) { abits as i64 } else { 0 }, 5);
            }
        }
        let n_coded = (0..vq_start).filter(|&band| is_coded(band)).count();
        if ssfs > 1 {
            let (code, len) = code_of(&BOOKS[TMODE_BOOKS], 0);
            (0..nch * n_coded).for_each(|_| w.put(code, len));
        }
        for _ in 0..nch {
            (0..n_coded).for_each(|_| w.put(scale, 7));
            (vq_start..subbands).for_each(|band| w.put(vq_of(band).1, 7));
        }
        // Audio.
        for _ in 0..nch {
            (vq_start..subbands).for_each(|band| w.put(vq_of(band).0, 10));
        }
        if s.lfe != 0 {
            let count = 2 * s.lfe as usize * ssfs;
            for i in 0..count {
                let t = (k * count + i) as f64;
                w.put((100.0 * (t * 0.05).sin()) as i64, 8);
            }
            w.put(100, 8);
        }
        for ssf in 0..ssfs {
            for ch in 0..nch {
                for band in (0..vq_start).filter(|&band| is_coded(band)) {
                    for j in 0..SSF_SAMPLES {
                        let t = (k * s.blocks + ssf * SSF_SAMPLES + j) as f64;
                        let v = 200.0 * (t * (0.05 + 0.11 * band as f64) + ch as f64).sin();
                        match book_of(abits as usize - 1) {
                            // (-1, 0 or 1: in every book.)
                            Some(book) => {
                                let (code, len) = code_of(book, v.signum() as i32 * (v.abs() > 50.0) as i32);
                                w.put(code, len);
                            }
                            None => w.put(v as i64, abits - 3),
                        }
                    }
                }
            }
        }
        w.put(0xffff, 16);
        w.into_frame(s.frame_bytes)
    }

    /// `plain` in `packing`, as a stream would hold it.
    pub(crate) fn pack(plain: &[u8], packing: Packing) -> Vec<u8> {
        let words: Vec<u16> = if packing.fourteen() {
            let n = packing.packed_len(plain.len()) / 2;
            let mut b = Bits::new(plain);
            // 14 bits a word, the top two copying bit 13.
            (0..n).map(|_| b.get_signed(14) as u16).collect()
        } else {
            plain.chunks(2).map(|w| u16::from_be_bytes([w[0], *w.get(1).unwrap_or(&0)])).collect()
        };
        match packing {
            Packing::Be16 | Packing::Be14 => words.iter().flat_map(|w| w.to_be_bytes()).collect(),
            Packing::Le16 | Packing::Le14 => words.iter().flat_map(|w| w.to_le_bytes()).collect(),
        }
    }

    /// A DTS-CD's PCM (16-bit stereo, interleaved): `lead` stereo samples of silence, then
    /// `frames` frames.
    pub(crate) fn cd_pcm(lead: usize, frames: usize) -> Vec<i16> {
        let mut bytes = vec![0u8; lead * 4];
        for k in 0..frames {
            bytes.extend(pack(&frame(CD, k), Packing::Le14));
        }
        bytes.as_chunks::<2>().0.iter().map(|&w| i16::from_le_bytes(w)).collect()
    }

    /// 16-bit stereo PCM carrying `frames` frames of `s` as IEC 61937 does (S/PDIF from a DVD
    /// player, `ffmpeg -f spdif`): to each frame a stretch of PCM as long as the frame plays,
    /// its burst preamble (Pa Pb Pc Pd), the frame in 16-bit words, zeros.
    pub(crate) fn iec_pcm(s: Shape, frames: usize) -> Vec<i16> {
        iec_pcm_sized(s, frames, |_| s.frame_bytes)
    }

    /// [`iec_pcm`] with frame `k` `size(k)` bytes long.
    fn iec_pcm_sized(s: Shape, frames: usize, size: impl Fn(usize) -> usize) -> Vec<i16> {
        let period = s.blocks * SUBBANDS * 4;
        let kind = match s.blocks * SUBBANDS {
            512 => 11,
            1024 => 12,
            _ => 13,
        };
        let mut bytes = Vec::new();
        for k in 0..frames {
            let f = frame(Shape { frame_bytes: size(k), ..s }, k);
            let start = bytes.len();
            for w in [0xf872u16, 0x4e1f, kind, (f.len() * 8) as u16] {
                bytes.extend(w.to_le_bytes());
            }
            bytes.extend(pack(&f, Packing::Le16));
            bytes.resize(start + period, 0);
        }
        bytes.as_chunks::<2>().0.iter().map(|&w| i16::from_le_bytes(w)).collect()
    }

    /// What `frames` frames of a stream decode to, one after the other.
    pub(crate) fn decoded(s: Shape, frames: usize) -> Vec<f32> {
        let mut d = Decoder::new();
        let mut out = Vec::new();
        for k in 0..frames {
            d.decode(&frame(s, k), &mut out).unwrap();
        }
        out
    }

    /// A pseudo-random sequence (xorshift), the same on every run.
    pub(crate) fn noise(seed: u64) -> impl Iterator<Item = u64> {
        let mut x = seed.max(1);
        std::iter::repeat_with(move || {
            x ^= x << 13;
            x ^= x >> 7;
            x ^= x << 17;
            x
        })
    }

    fn sniff(pcm: &[i16]) -> Verdict {
        let mut s = Sniffer::new();
        for piece in pcm.chunks(4608) {
            if let v @ (Verdict::Pcm | Verdict::Dts(..)) = s.feed(piece) {
                return v;
            }
        }
        s.end()
    }

    #[test]
    fn a_synthetic_frame_decodes_to_5_1_sound() {
        let h = parse_header(&frame(CD, 0)).unwrap();
        assert_eq!((h.sample_rate, h.channels(), h.samples(), h.frame_bytes), (44_100, 6, 1024, 3584));
        use Speaker::*;
        assert_eq!(h.layout(), vec![FrontLeft, FrontRight, FrontCenter, Lfe, SideLeft, SideRight]);
        let out = decoded(CD, 4);
        assert_eq!(out.len(), 4 * 1024 * 6);
        for ch in 0..6 {
            let peak = out.iter().skip(ch).step_by(6).fold(0f32, |m, &x| m.max(x.abs()));
            assert!(peak > 0.01 && peak < 1.0, "channel {ch}: peak {peak}");
        }
    }

    /// Prediction applies to every band that asks for it, the VQ-coded ones too (as in
    /// FFmpeg's decoder).
    #[test]
    fn vq_bands_are_predicted_too() {
        let (predicted, predictor) = (6, 1234);
        let bands = Bands { vq_start: 5, predict: 1 << predicted | 1 << 1, predictor, ..PLAIN };
        let mut d = Decoder::new();
        let mut out = Vec::new();
        d.decode(&frame_coded(CD, 0, bands), &mut out).unwrap();
        // The band's VQ samples, scaled, then predicted from the ones before (none yet).
        let (index, scale) = vq_of(predicted);
        let sf = t::SCALE_FACTOR_QUANT7[scale as usize] as f32 / 16.0;
        let coef = t::ADPCM_VB[predictor].map(|v| v as f32 / 8192.0);
        assert!(coef.iter().any(|&c| c != 0.0));
        let mut want = [0f32; ADPCM_COEFFS + 32];
        for j in 0..32 {
            let x = clip23(t::HIGH_FREQ_VQ[index as usize][j] as f32 * sf);
            let at = ADPCM_COEFFS + j;
            let p = coef[0] * want[at - 1] + coef[1] * want[at - 2] + coef[2] * want[at - 3] + coef[3] * want[at - 4];
            want[at] = clip23(x + clip23(p));
        }
        for ch in 0..5 {
            assert_eq!(d.subband[ch][predicted][ADPCM_COEFFS..ADPCM_COEFFS + 32], want[ADPCM_COEFFS..], "channel {ch}");
        }
        // And it is heard: without the prediction there, the sound differs.
        let mut plain = Vec::new();
        Decoder::new().decode(&frame_coded(CD, 0, Bands { predict: 1 << 1, ..bands }), &mut plain).unwrap();
        assert_eq!(plain.len(), out.len());
        assert_ne!(plain, out);
    }

    /// A VQ start past the active subbands: no VQ bands, and the bands up to it are read (and
    /// dropped) like active ones, as FFmpeg reads them. The frames decode to what the active
    /// bands hold.
    #[test]
    fn a_vq_start_past_the_subbands_is_read_through() {
        let play = |bands: Bands| {
            let mut d = Decoder::new();
            let mut out = Vec::new();
            for k in 0..3 {
                d.decode(&frame_coded(CD, k, bands), &mut out).unwrap();
            }
            out
        };
        let want = play(PLAIN);
        assert_eq!(want, decoded(CD, 3));
        for (vq_start, coded) in [(12, 0xf0f), (32, 0x0f0f_000f), (9, 0x10f)] {
            let got = play(Bands { vq_start, coded, ..PLAIN });
            assert_eq!(got, want, "VQ start {vq_start}");
        }
        // Prediction asked for in an active band past them still applies.
        let bands = Bands { vq_start: 12, coded: 0xf0f, predict: 1 << 2, predictor: 99, ..PLAIN };
        assert_eq!(play(bands), play(Bands { vq_start: 8, coded: 0xf, ..bands }));
    }

    /// A stream's last frame may be flagged a termination frame: it plays like the others.
    #[test]
    fn a_termination_frame_plays() {
        let mut f = frame(CD, 0);
        f[4] &= 0x7f;
        assert_eq!(parse_header(&f), parse_header(&frame(CD, 0)));
        let mut out = Vec::new();
        Decoder::new().decode(&f, &mut out).unwrap();
        assert_eq!(out, decoded(CD, 1));
        // Deficit samples are still not played.
        f[4] = (f[4] & 0x83) | 29 << 2;
        assert!(parse_header(&f).is_none());

        // Found last in a stream in every packing (in 14 bits its sync pattern differs).
        let plain: Vec<Vec<u8>> = (0..CHAIN)
            .map(|k| {
                let mut f = frame(CD, k);
                if k == CHAIN - 1 {
                    f[4] &= 0x7f;
                }
                f
            })
            .collect();
        for packing in [Packing::Be16, Packing::Le16, Packing::Be14, Packing::Le14] {
            let mut f = Framer::at(0, None);
            f.push(&plain.iter().flat_map(|p| pack(p, packing)).collect::<Vec<u8>>());
            let mut got = Vec::new();
            while let Some(fr) = f.next_frame() {
                got.push(fr.plain.to_vec());
            }
            assert_eq!(got, plain, "{packing:?}");
        }
        // A DTS-CD that ends with one is told by its frames and plays to its end.
        let bytes: Vec<u8> = plain.iter().flat_map(|p| pack(p, Packing::Le14)).collect();
        let pcm: Vec<i16> = bytes.as_chunks::<2>().0.iter().map(|&w| i16::from_le_bytes(w)).collect();
        assert!(matches!(sniff(&pcm), Verdict::Dts(Packing::Le14, _)));
        let mut s = Stream::new(Packing::Le14, 6, 0, 1, 4);
        let mut out = Vec::new();
        s.feed(&bytes, &mut out);
        drain(&mut s, &mut out);
        s.finish(bytes.len() as u64 / 4, &mut out);
        drain(&mut s, &mut out);
        assert_eq!(out, decoded(CD, CHAIN));
    }

    /// A frame of an odd number of bytes, the last of them its check word's: read whole, from
    /// 16-bit words either way round.
    #[test]
    fn an_odd_sized_frame_keeps_its_last_byte() {
        // Frames just as long as what they hold, which is an odd number of bytes.
        let held = |bands: Bands| frame_coded(Shape { frame_bytes: 4000, ..CD }, 0, bands).iter().rposition(|&b| b != 0).unwrap() + 1;
        let bands = (1..=0xffu32).map(|coded| Bands { coded, ..PLAIN }).find(|&b| held(b) % 2 == 1).unwrap();
        let s = Shape { frame_bytes: held(bands), ..CD };
        let plain: Vec<Vec<u8>> = (0..3).map(|k| frame_coded(s, k, bands)).collect();
        let n = s.frame_bytes;
        assert!(Decoder::new().decode(&plain[0][..n - 1], &mut Vec::new()).is_err());
        // Back to back in the plain form; little-endian, in whole words.
        let be: Vec<u8> = plain.concat();
        let le: Vec<u8> = plain.iter().flat_map(|p| pack(p, Packing::Le16)).collect();
        for (packing, bytes) in [(Packing::Be16, be), (Packing::Le16, le)] {
            let mut f = Framer::at(0, None);
            f.push(&bytes);
            let mut d = Decoder::new();
            let mut k = 0;
            while let Some(fr) = f.next_frame() {
                assert_eq!(fr.plain[..n], plain[k], "{packing:?} frame {k}");
                d.decode(fr.plain, &mut Vec::new()).unwrap();
                k += 1;
            }
            assert_eq!(k, 3, "{packing:?}");
        }
    }

    /// A Huffman-coded band's scale factor, adjusted, is held to 23 bits before it scales the
    /// quantizer's step (as in FFmpeg).
    #[test]
    fn an_adjusted_scale_factor_is_held_to_23_bits() {
        let (scale, adj, abits) = (124, 3, 5);
        assert!((t::SCALE_FACTOR_QUANT7[scale] as u64 * t::SCALE_FACTOR_ADJ[adj] as u64) >> 22 > 8_388_607);
        let mut d = Decoder::new();
        d.decode(&frame_coded(CD, 0, Bands { scale: scale as i64, abits, huffman: Some(adj), ..PLAIN }), &mut Vec::new()).unwrap();
        // Indexes of -1, 0 and 1: a step's worth, at the scale factor held to 23 bits.
        let step = (t::LOSSY_QUANT[abits as usize] as f64 * 8_388_607.0 / (1 << 22) as f64) as f32;
        for ch in 0..5 {
            let band = &d.subband[ch][0][ADPCM_COEFFS..ADPCM_COEFFS + 32];
            assert!(band.iter().any(|&x| x != 0.0), "channel {ch}");
            assert!(band.iter().all(|&x| x == 0.0 || x.abs() == step), "channel {ch}: {band:?}");
        }
    }

    /// Frames of a stream can differ in size (a variable bit rate; in IEC 61937, a burst holds
    /// what its frame takes): they make a chain all the same, back to back or in bursts.
    #[test]
    fn frames_of_different_sizes_make_a_chain() {
        let size = |s: Shape, k: usize| if k.is_multiple_of(2) { s.frame_bytes } else { s.frame_bytes - 202 };
        let bytes: Vec<u8> = (0..12).flat_map(|k| pack(&frame(Shape { frame_bytes: size(CD, k), ..CD }, k), Packing::Le14)).collect();
        let pcm: Vec<i16> = bytes.as_chunks::<2>().0.iter().map(|&w| i16::from_le_bytes(w)).collect();
        assert!(matches!(sniff(&pcm), Verdict::Dts(Packing::Le14, _)));
        for s in [Shape { rate: 48_000, amode: 9, lfe: 2, blocks: 16, frame_bytes: 1006 }, Shape { frame_bytes: 2012, ..CD }] {
            let pcm = iec_pcm_sized(s, 12, |k| size(s, k));
            assert!(matches!(sniff(&pcm), Verdict::Dts(Packing::Le16, _)), "{} Hz", s.rate);
        }
        // Frames of streams that differ otherwise (here every other one stereo) make none.
        let stereo = Shape { amode: 2, lfe: 0, ..CD };
        let bytes: Vec<u8> = (0..12usize).flat_map(|k| pack(&frame(if k.is_multiple_of(2) { CD } else { stereo }, k), Packing::Le14)).collect();
        let pcm: Vec<i16> = bytes.as_chunks::<2>().0.iter().map(|&w| i16::from_le_bytes(w)).collect();
        assert_eq!(sniff(&pcm), Verdict::Pcm);
    }

    #[test]
    fn every_packing_frames_the_same() {
        let plain: Vec<Vec<u8>> = (0..5).map(|k| frame(CD, k)).collect();
        for packing in [Packing::Be16, Packing::Le16, Packing::Be14, Packing::Le14] {
            // Some junk in front, and the stream in uneven pieces.
            let mut bytes = vec![0x55u8; 37];
            for p in &plain {
                bytes.extend(pack(p, packing));
            }
            let mut f = Framer::at(1000, None);
            let mut got = Vec::new();
            for piece in bytes.chunks(777) {
                f.push(piece);
                while let Some(fr) = f.next_frame() {
                    assert_eq!(fr.packing, packing);
                    got.push((fr.offset, fr.plain.to_vec()));
                }
            }
            assert_eq!(got.len(), 5, "{packing:?}");
            let len = packing.packed_len(3584) as u64;
            for (k, (offset, p)) in got.iter().enumerate() {
                assert_eq!(*offset, 1000 + 37 + k as u64 * len, "{packing:?} frame {k}");
                assert_eq!(p, &plain[k], "{packing:?} frame {k}");
            }
        }
    }

    #[test]
    fn a_dts_cd_is_told_by_its_frames() {
        let pcm = cd_pcm(141, 12);
        let Verdict::Dts(packing, h) = sniff(&pcm) else { panic!("not found") };
        assert_eq!((packing, h.sample_rate, h.channels()), (Packing::Le14, 44_100, 6));
        // After seconds of digital silence (a pregap), even a long one.
        for secs in [8, 40] {
            let mut late = vec![0i16; 44_100 * 2 * secs];
            late.extend(&pcm);
            assert!(matches!(sniff(&late), Verdict::Dts(..)), "{secs} s of silence first");
        }
        // Past that, a silent start is taken as PCM, without reading on to the file's end.
        let (mut s, zeros, mut fed) = (Sniffer::new(), [0i16; 4608], 0);
        while s.feed(&zeros) == Verdict::Undecided {
            fed += zeros.len();
            assert!(fed <= SILENCE_WITHIN as usize + zeros.len(), "still undecided after {fed} samples of silence");
        }
        assert_eq!(s.end(), Verdict::Pcm);
        // Too short a chain is not enough.
        assert_eq!(sniff(&cd_pcm(0, CHAIN - 1)), Verdict::Pcm);
    }

    /// DTS in IEC 61937 bursts (a frame to each frame's time of PCM, zeros after it), at 48 and
    /// 44.1 kHz, frames of 512 and 1024 samples.
    #[test]
    fn dts_in_iec_61937_bursts_is_told_by_its_frames() {
        let shapes = [Shape { rate: 48_000, amode: 9, lfe: 2, blocks: 16, frame_bytes: 1006 }, Shape { frame_bytes: 2012, ..CD }];
        for s in shapes {
            let pcm = iec_pcm(s, 12);
            let Verdict::Dts(packing, h) = sniff(&pcm) else { panic!("{} Hz: not found", s.rate) };
            assert_eq!((packing, h.sample_rate, h.channels(), h.samples()), (Packing::Le16, s.rate, 6, s.blocks * 32));
            let mut late = vec![0i16; 44_100 * 2];
            late.extend(&pcm);
            assert!(matches!(sniff(&late), Verdict::Dts(..)));
            assert_eq!(sniff(&iec_pcm(s, CHAIN - 1)), Verdict::Pcm);
            // Every third frame a sample off its place: no chain.
            let mut off = pcm.clone();
            for k in [9, 6, 3] {
                off.splice(k * s.blocks * 64..k * s.blocks * 64, [0, 0]);
            }
            assert_eq!(sniff(&off), Verdict::Pcm);

            // Each frame plays where its burst starts (behind the preamble's two samples), as
            // many samples out as went in.
            let bytes: Vec<u8> = pcm.iter().flat_map(|s| s.to_le_bytes()).collect();
            let mut st = Stream::new(Packing::Le16, 6, 0, 1, 4);
            let mut out = Vec::new();
            for piece in bytes.chunks(1000) {
                st.feed(piece, &mut out);
                drain(&mut st, &mut out);
            }
            let mut want = vec![0f32; 2 * 6];
            want.extend(decoded(s, 12));
            assert_eq!(out, want);
        }
    }

    #[test]
    fn music_and_noise_are_never_taken_for_dts() {
        let rate = 44_100.0;
        // Tones, loud and quiet.
        for amp in [0.9, 0.1, 0.001] {
            let pcm: Vec<i16> = (0..44_100 * 4)
                .flat_map(|i| {
                    let t = i as f64 / rate;
                    let l = amp * ((2.0 * PI * 440.0 * t).sin() * 0.6 + (2.0 * PI * 3_100.0 * t).sin() * 0.4);
                    let r = amp * (2.0 * PI * 554.0 * t).sin();
                    [(l * 32_767.0) as i16, (r * 32_767.0) as i16]
                })
                .collect();
            assert_eq!(sniff(&pcm), Verdict::Pcm, "tones at {amp}");
        }
        // White noise.
        let pcm: Vec<i16> = noise(7).take(44_100 * 2 * 4).map(|x| x as i16).collect();
        assert_eq!(sniff(&pcm), Verdict::Pcm);
        // Noise with sync words in it where a DTS-CD has them, in every packing.
        for packing in [Packing::Be16, Packing::Le16, Packing::Be14, Packing::Le14] {
            let sync = pack(&frame(CD, 0)[..16], packing);
            let mut bytes: Vec<u8> = noise(11).take(44_100 * 4 * 4).map(|x| x as u8).collect();
            for at in (0..bytes.len() - 64).step_by(packing.packed_len(3584)) {
                bytes[at..at + 6].copy_from_slice(&sync[..6]);
            }
            let pcm: Vec<i16> = bytes.as_chunks::<2>().0.iter().map(|&w| i16::from_le_bytes(w)).collect();
            assert_eq!(sniff(&pcm), Verdict::Pcm, "sync words, {packing:?}");
            // Whole valid headers, every frame's place: the audio still doesn't decode.
            for at in (0..bytes.len() - 64).step_by(packing.packed_len(3584)) {
                bytes[at..at + sync.len()].copy_from_slice(&sync);
            }
            let pcm: Vec<i16> = bytes.as_chunks::<2>().0.iter().map(|&w| i16::from_le_bytes(w)).collect();
            assert_eq!(sniff(&pcm), Verdict::Pcm, "headers, {packing:?}");
        }
        // Silence, and nothing at all.
        assert_eq!(sniff(&vec![0; 44_100 * 2 * 30]), Verdict::Pcm);
        assert_eq!(sniff(&[]), Verdict::Pcm);
    }

    /// The output keeps time with the PCM: each frame where it lies, the same length in all.
    #[test]
    fn a_stream_puts_every_frame_where_it_lies() {
        let (lead, frames) = (141, 8);
        let pcm = cd_pcm(lead, frames);
        let bytes: Vec<u8> = pcm.iter().flat_map(|s| s.to_le_bytes()).collect();
        let want = decoded(CD, frames);
        let mut s = Stream::new(Packing::Le14, 6, 0, 1, 4);
        let mut out = Vec::new();
        for piece in bytes.chunks(1234) {
            s.feed(piece, &mut out);
            drain(&mut s, &mut out);
        }
        s.finish(bytes.len() as u64 / 4, &mut out);
        drain(&mut s, &mut out);
        assert_eq!(out.len(), pcm.len() / 2 * 6);
        assert!(out[..lead * 6].iter().all(|&x| x == 0.0));
        assert_eq!(&out[lead * 6..], &want[..]);
        // Fed from the third frame on (a seek): it plays from there, in its place.
        let from = lead + 2 * 1024;
        let mut s = Stream::new(Packing::Le14, 6, 0, 1, 4).starting(from as u64 * 4, from as u64);
        let mut tail = Vec::new();
        s.feed(&bytes[from * 4..], &mut tail);
        drain(&mut s, &mut tail);
        s.finish(bytes.len() as u64 / 4, &mut tail);
        drain(&mut s, &mut tail);
        assert_eq!(tail.len(), out.len() - from * 6);
    }

    /// The rest of what a stream holds, a part at a time.
    fn drain(s: &mut Stream, out: &mut Vec<f32>) {
        while s.pending() {
            s.feed(&[], out);
        }
    }

    /// A long gap (a damaged stretch, or the end of a stream that stopped early) comes out a
    /// part at a time, never all at once: one call's output stays small, whatever the gap.
    #[test]
    fn a_long_gap_comes_out_a_part_at_a_time() {
        let frames = 3;
        let mut bytes: Vec<u8> = cd_pcm(0, frames).iter().flat_map(|s| s.to_le_bytes()).collect();
        // A minute of zeros (44.1k frames of 4 bytes a second), far more than one call's part.
        let gap = 60 * 44_100 * 4;
        let tail = bytes.clone();
        let mut s = Stream::new(Packing::Le14, 6, 0, 1, 4);
        let (mut total, mut most) = (0usize, 0usize);
        let mut take = |s: &mut Stream, piece: Option<&[u8]>, end: Option<u64>| {
            let mut out = Vec::new();
            match (piece, end) {
                (Some(p), _) => s.feed(p, &mut out),
                (None, Some(e)) => s.finish(e, &mut out),
                (None, None) => s.feed(&[], &mut out),
            }
            total += out.len() / 6;
            most = most.max(out.len() / 6);
        };
        take(&mut s, Some(&bytes), None);
        while s.pending() {
            take(&mut s, None, None);
        }
        // The frames after the gap: their place is a minute on.
        bytes = vec![0; gap];
        bytes.extend_from_slice(&tail);
        let mut s2 = Stream::new(Packing::Le14, 6, 0, 1, 4);
        take(&mut s2, Some(&bytes), None);
        while s2.pending() {
            take(&mut s2, None, None);
        }
        // And a stream that ends a minute after its last frame.
        take(&mut s, None, Some((tail.len() + gap) as u64 / 4));
        while s.pending() {
            take(&mut s, None, None);
        }
        assert_eq!(total, tail.len() / 4 + bytes.len() / 4 + gap / 4);
        assert!(most <= MAX_OUT as usize + 1024, "{most}");
    }

    /// Damage anywhere never panics: a frame that doesn't decode is silence, the stream keeps
    /// its length, the frames after it play.
    #[test]
    fn corrupt_frames_are_silence() {
        let frames = 6;
        let clean: Vec<u8> = cd_pcm(0, frames).iter().flat_map(|s| s.to_le_bytes()).collect();
        let play = |bytes: &[u8]| {
            let mut s = Stream::new(Packing::Le14, 6, 0, 1, 4);
            let mut out = Vec::new();
            for piece in bytes.chunks(3000) {
                s.feed(piece, &mut out);
                drain(&mut s, &mut out);
            }
            s.finish(bytes.len() as u64 / 4, &mut out);
            drain(&mut s, &mut out);
            out
        };
        let want = play(&clean);
        let frame = |out: &[f32], k: usize| out[k * 1024 * 6..(k + 1) * 1024 * 6].to_vec();
        // Bytes of the third frame changed, a few or a run of them (its audio is in its first
        // thousand bytes, the rest is padding).
        let mut rng = noise(3);
        for round in 0..300 {
            let mut bytes = clean.clone();
            let at = 2 * 4096 + (rng.next().unwrap() % 1000) as usize;
            let n = if round % 2 == 0 { 1 + round % 4 } else { 1 + (rng.next().unwrap() % 600) as usize };
            for b in &mut bytes[at..(at + n).min(3 * 4096)] {
                *b ^= 1 + rng.next().unwrap() as u8 % 255;
            }
            let out = play(&bytes);
            assert_eq!(out.len(), want.len());
            assert!(out.iter().all(|x| x.is_finite() && x.abs() < 64.0));
            assert_eq!(out[..2 * 1024 * 6], want[..2 * 1024 * 6]);
        }
        // A frame whose audio is noise: silence, and the next frames play.
        let mut bytes = clean.clone();
        bytes[2 * 4096 + 20..3 * 4096].iter_mut().zip(noise(5)).for_each(|(b, x)| *b = x as u8);
        let out = play(&bytes);
        assert_eq!(frame(&out, 1), frame(&want, 1));
        assert!(frame(&out, 2).iter().all(|&x| x == 0.0));
        assert!(frame(&out, 4).iter().any(|&x| x.abs() > 0.01));
        // Cut short, or garbage after a valid header: an error, never a panic.
        let mut d = Decoder::new();
        let good = super::tests::frame(CD, 0);
        let mut out = Vec::new();
        for cut in [16, 17, 40, 200, 600] {
            assert!(d.decode(&good[..cut], &mut out).is_err(), "cut at {cut}");
        }
        assert!(out.is_empty());
        for seed in 1..2000 {
            let mut f = good.clone();
            f[16..].iter_mut().zip(noise(seed)).for_each(|(b, x)| *b = x as u8);
            let _ = d.decode(&f, &mut out);
        }
        assert!(out.iter().all(|x| x.is_finite()));
    }

    /// The decoder against FFmpeg's on real streams: $BITSPRING_DTS_CORE names pairs of files,
    /// `stream:reference,…` (a stream in any packing, and what `ffmpeg -i stream -f f32le`
    /// makes of it, 5.1). Ignored by default.
    #[test]
    #[ignore]
    fn against_ffmpeg() {
        let pairs = std::env::var("BITSPRING_DTS_CORE").expect("BITSPRING_DTS_CORE");
        for pair in pairs.split(',') {
            let (stream, reference) = pair.split_once(':').unwrap();
            let bytes = std::fs::read(stream).unwrap();
            let want: Vec<f32> = std::fs::read(reference).unwrap().as_chunks::<4>().0.iter().map(|&b| f32::from_le_bytes(b)).collect();
            let started = std::time::Instant::now();
            let mut f = Framer::at(0, None);
            f.push(&bytes);
            let mut d = Decoder::new();
            let (mut got, mut frames) = (Vec::new(), 0);
            while let Some(fr) = f.next_frame() {
                d.decode(fr.plain, &mut got).unwrap();
                frames += 1;
            }
            let took = started.elapsed().as_secs_f64();
            assert!(!got.is_empty() && !want.is_empty(), "{stream}: nothing decoded");
            assert_eq!(got.len(), want.len(), "{stream}: {} samples, FFmpeg's {}", got.len() / 6, want.len() / 6);
            let n = got.len() / 6;
            let rate = parse_header(&{
                let mut f = Framer::at(0, None);
                f.push(&bytes);
                f.next_frame().unwrap().plain.to_vec()
            })
            .unwrap()
            .sample_rate;
            let secs = n as f64 / rate as f64;
            eprintln!("{stream}: {frames} frames, {secs:.1} s in {took:.2} s ({:.0}x real time)", secs / took);
            for ch in 0..6 {
                let (mut sig, mut err, mut worst) = (0f64, 0f64, 0f32);
                for i in 0..n {
                    let (a, b) = (got[i * 6 + ch], want[i * 6 + ch]);
                    sig += (b as f64).powi(2);
                    err += ((a - b) as f64).powi(2);
                    worst = worst.max((a - b).abs());
                }
                let db = 10.0 * (err / sig.max(1e-30)).log10();
                eprintln!("  channel {ch}: error {db:.1} dB, worst {worst:.2e}");
                assert!(db < -100.0, "channel {ch}: {db:.1} dB");
            }
        }
    }
}
