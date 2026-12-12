//! How a DAC wants native DSD on the wire, and putting DSD bits there.
//!
//! A UAC 2.0 RAW_DATA alt says how wide its subslot is but not how the DSD bits sit in it, so
//! a layout is three choices: the word (1, 2 or 4 bytes per channel per frame), the order of
//! a word's bytes in time (the oldest byte first or last on the wire), and the order of a
//! byte's bits in time (the oldest bit in the MSB, or in the LSB). Frames interleave channels
//! word by word, like Type I PCM.
//!
//! The engine hands DSD over as payloads: 16 bits of one channel, the oldest bit in the MSB
//! (what a DoP frame carries, and how a DSD track counts its frames). [`NativePacker`] puts
//! each payload's two bytes straight where the layout wants them in a transfer, so nothing in
//! between is ever written.

use super::rates::DsdRate;

/// Bytes per channel per frame.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, serde::Serialize, serde::Deserialize)]
pub enum Word {
    W8,
    W16,
    W32,
}

impl Word {
    pub fn bytes(self) -> usize {
        match self {
            Self::W8 => 1,
            Self::W16 => 2,
            Self::W32 => 4,
        }
    }
}

/// Where a word's oldest byte goes on the wire.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, serde::Serialize, serde::Deserialize)]
pub enum ByteOrder {
    /// The oldest byte first: "big-endian" DSD (DSD_U32_BE, DSD_U16_BE).
    OldestFirst,
    /// The oldest byte last: "little-endian" DSD (DSD_U32_LE, DSD_U16_LE).
    OldestLast,
}

/// Where a byte's oldest bit is.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, serde::Serialize, serde::Deserialize)]
pub enum BitOrder {
    /// In the MSB, as DSF's big-endian and DSDIFF store it.
    OldestMsb,
    /// In the LSB: "bit-reversed".
    OldestLsb,
}

/// A native DSD wire layout.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, serde::Serialize, serde::Deserialize)]
pub struct DsdLayout {
    pub word: Word,
    pub bytes: ByteOrder,
    pub bits: BitOrder,
}

/// DSD silence: equal ones and zeros, no DC. All-zero DSD is a full-scale DC step.
pub const IDLE: u8 = 0x69;

impl DsdLayout {
    /// What XMOS- and Thesycon-based DACs take: 32 bits per channel, the oldest byte first.
    pub const U32_BE: Self = Self { word: Word::W32, bytes: ByteOrder::OldestFirst, bits: BitOrder::OldestMsb };
    pub const U32_LE: Self = Self { word: Word::W32, bytes: ByteOrder::OldestLast, bits: BitOrder::OldestMsb };
    pub const U16_BE: Self = Self { word: Word::W16, bytes: ByteOrder::OldestFirst, bits: BitOrder::OldestMsb };
    pub const U16_LE: Self = Self { word: Word::W16, bytes: ByteOrder::OldestLast, bits: BitOrder::OldestMsb };
    pub const U16_LE_REV: Self = Self { word: Word::W16, bytes: ByteOrder::OldestLast, bits: BitOrder::OldestLsb };
    pub const U16_BE_REV: Self = Self { word: Word::W16, bytes: ByteOrder::OldestFirst, bits: BitOrder::OldestLsb };
    pub const U32_BE_REV: Self = Self { word: Word::W32, bytes: ByteOrder::OldestFirst, bits: BitOrder::OldestLsb };
    pub const U32_LE_REV: Self = Self { word: Word::W32, bytes: ByteOrder::OldestLast, bits: BitOrder::OldestLsb };
    pub const U8: Self = Self { word: Word::W8, bytes: ByteOrder::OldestFirst, bits: BitOrder::OldestMsb };
    pub const U8_REV: Self = Self { word: Word::W8, bytes: ByteOrder::OldestFirst, bits: BitOrder::OldestLsb };

    /// Every distinct layout (a 1-byte word has no byte order).
    pub const ALL: [Self; 10] = [
        Self::U32_BE,
        Self::U32_LE,
        Self::U16_BE,
        Self::U16_LE,
        Self::U16_LE_REV,
        Self::U8,
        Self::U8_REV,
        Self::U16_BE_REV,
        Self::U32_BE_REV,
        Self::U32_LE_REV,
    ];

    /// The same bytes on the wire: a 1-byte word's byte order means nothing.
    pub fn wire_eq(self, other: Self) -> bool {
        self.word == other.word && self.bits == other.bits && (self.word == Word::W8 || self.bytes == other.bytes)
    }

    /// Bytes per channel per frame: the RAW_DATA alt's bSubslotSize.
    pub fn subslot_bytes(self) -> usize {
        self.word.bytes()
    }

    /// Frames per second on the wire for `dsd`: what the alt's clock runs at (DSD / 32 for a
    /// 4-byte word: DSD64 is 88.2 kHz).
    pub fn frame_rate(self, dsd: DsdRate) -> u32 {
        dsd.hz() / (8 * self.subslot_bytes() as u32)
    }

    /// A DSD byte as it goes on the wire.
    #[inline(always)]
    pub fn wire_byte(self, b: u8) -> u8 {
        match self.bits {
            BitOrder::OldestMsb => b,
            BitOrder::OldestLsb => b.reverse_bits(),
        }
    }

    /// The wire byte the DAC reads as [`IDLE`]: 0x69, or 0x96 where bits go the other way.
    pub fn idle(self) -> u8 {
        self.wire_byte(IDLE)
    }

    /// Where DSD byte `k` of a channel (counted in time from a transfer's start) goes: the
    /// frame, and the byte within that channel's word.
    #[inline(always)]
    fn position(self, k: usize) -> (usize, usize) {
        let b = self.subslot_bytes();
        let i = k % b;
        (k / b, if self.bytes == ByteOrder::OldestFirst { i } else { b - 1 - i })
    }

    /// Byte offset in a transfer of `channels` channels of DSD byte `k` of channel `c`.
    #[inline(always)]
    pub fn offset(self, k: usize, c: usize, channels: usize) -> usize {
        let (frame, i) = self.position(k);
        let b = self.subslot_bytes();
        (frame * channels + c) * b + i
    }

    /// ALSA's native DSD sample formats, by the names alsa-lib gives them, as layouts.
    ///
    /// alsa-lib documents each as DSD bits packed into a 1-, 2- or 4-byte unsigned word, the
    /// oldest bit in the word's MSB, the word stored in the format's endianness. So the oldest
    /// byte is the word's high byte: first in memory for `_BE`, last for `_LE`. Bits always go
    /// oldest-in-MSB through the API: a DAC that wants them reversed is the kernel's business.
    pub const ALSA: [(&'static str, Self); 5] = [
        ("DSD_U32_BE", Self::U32_BE),
        ("DSD_U32_LE", Self::U32_LE),
        ("DSD_U16_BE", Self::U16_BE),
        ("DSD_U16_LE", Self::U16_LE),
        ("DSD_U8", Self::U8),
    ];

    /// The layout of ALSA format `name` ("DSD_U32_BE"…), if it is a native DSD format.
    pub fn from_alsa(name: &str) -> Option<Self> {
        Self::ALSA.iter().find(|(n, _)| *n == name).map(|&(_, l)| l)
    }

    /// The name the report uses ("DSD_U32_BE", "DSD_U8 bit-reversed").
    pub fn name(self) -> String {
        let order = match (self.word, self.bytes) {
            (Word::W8, _) => "",
            (_, ByteOrder::OldestFirst) => "_BE",
            (_, ByteOrder::OldestLast) => "_LE",
        };
        let rev = if self.bits == BitOrder::OldestLsb { " bit-reversed" } else { "" };
        format!("DSD_U{}{order}{rev}", 8 * self.subslot_bytes())
    }
}

/// Channels a native stream may carry: stereo now, room for multichannel DSD.
pub const MAX_CHANNELS: usize = 8;

/// Puts payloads into native transfers, one stream's worth: it keeps what a transfer can't
/// hold (with 1-byte words, an odd number of bytes per channel leaves a payload's second
/// byte over) for the start of the next one. Realtime-safe: no allocation, no locks.
#[derive(Debug, Clone)]
pub struct NativePacker {
    layout: DsdLayout,
    channels: usize,
    /// The byte over from the last transfer, per channel, if any.
    carry: Option<[u8; MAX_CHANNELS]>,
    /// For the transfer begun: DSD bytes per channel it holds, and how many of them the carry
    /// took at its start.
    cap: usize,
    lead: usize,
}

impl NativePacker {
    pub fn new(layout: DsdLayout, channels: usize) -> Self {
        assert!((1..=MAX_CHANNELS).contains(&channels), "{channels} channels");
        Self { layout, channels, carry: None, cap: 0, lead: 0 }
    }

    pub fn layout(&self) -> DsdLayout {
        self.layout
    }

    pub fn channels(&self) -> usize {
        self.channels
    }

    /// Begin a transfer of whole frames: every byte becomes idle, but the carry, which goes
    /// first. Returns how many payloads per channel to render into it (the last one may only
    /// half fit; [`NativePacker::put`] keeps the rest).
    pub fn begin(&mut self, data: &mut [u8]) -> usize {
        data.fill(self.layout.idle());
        self.begin_prefilled(data)
    }

    /// [`NativePacker::begin`] for a transfer that already holds the layout's idle byte
    /// throughout (a USB stream fills every transfer so before rendering into it): saves
    /// writing it twice on the realtime thread.
    pub fn begin_prefilled(&mut self, data: &mut [u8]) -> usize {
        let frame = self.channels * self.layout.subslot_bytes();
        debug_assert!(data.len().is_multiple_of(frame), "{} bytes, frames of {frame}", data.len());
        debug_assert!(data.iter().all(|&b| b == self.layout.idle()), "a transfer not filled with idle");
        self.cap = data.len() / self.channels;
        self.lead = 0;
        if self.cap > 0
            && let Some(carry) = self.carry.take()
        {
            for (c, &b) in carry[..self.channels].iter().enumerate() {
                data[self.layout.offset(0, c, self.channels)] = b;
            }
            self.lead = 1;
        }
        (self.cap - self.lead).div_ceil(2)
    }

    /// Payload `n` (counted from the transfer's start) of channel `c`: 16 DSD bits, the oldest
    /// in the MSB.
    #[inline(always)]
    pub fn put(&mut self, data: &mut [u8], n: usize, c: usize, payload: u16) {
        let k = self.lead + 2 * n;
        let [older, newer] = payload.to_be_bytes();
        let l = self.layout;
        data[l.offset(k, c, self.channels)] = l.wire_byte(older);
        if k + 1 < self.cap {
            data[l.offset(k + 1, c, self.channels)] = l.wire_byte(newer);
        } else {
            self.carry.get_or_insert([l.idle(); MAX_CHANNELS])[c] = l.wire_byte(newer);
        }
    }

    /// Forget the byte over (a seek, a new stream: it belongs to what went before).
    pub fn reset(&mut self) {
        self.carry = None;
    }

    /// Whether a byte waits for the next transfer.
    pub fn carrying(&self) -> bool {
        self.carry.is_some()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Two channels, payloads `0xL0L1`, `0xL2L3`… on the left and `0xR0R1`… on the right,
    /// as distinct bytes: left n → 0x10 + n, right n → 0x80 + n.
    fn pack(layout: DsdLayout, frames: usize) -> Vec<u8> {
        let mut p = NativePacker::new(layout, 2);
        let mut data = vec![0u8; frames * 2 * layout.subslot_bytes()];
        let n = p.begin(&mut data);
        for i in 0..n {
            p.put(&mut data, i, 0, u16::from_be_bytes([0x10 + 2 * i as u8, 0x11 + 2 * i as u8]));
            p.put(&mut data, i, 1, u16::from_be_bytes([0x80 + 2 * i as u8, 0x81 + 2 * i as u8]));
        }
        data
    }

    /// Every layout puts the bytes exactly where it says, frame by frame.
    #[test]
    fn golden_placement() {
        assert_eq!(pack(DsdLayout::U32_BE, 2), [0x10, 0x11, 0x12, 0x13, 0x80, 0x81, 0x82, 0x83, 0x14, 0x15, 0x16, 0x17, 0x84, 0x85, 0x86, 0x87]);
        assert_eq!(pack(DsdLayout::U32_LE, 1), [0x13, 0x12, 0x11, 0x10, 0x83, 0x82, 0x81, 0x80]);
        assert_eq!(pack(DsdLayout::U16_BE, 2), [0x10, 0x11, 0x80, 0x81, 0x12, 0x13, 0x82, 0x83]);
        assert_eq!(pack(DsdLayout::U16_LE, 2), [0x11, 0x10, 0x81, 0x80, 0x13, 0x12, 0x83, 0x82]);
        let r = |b: u8| b.reverse_bits();
        assert_eq!(pack(DsdLayout::U16_LE_REV, 1), [r(0x11), r(0x10), r(0x81), r(0x80)]);
        assert_eq!(pack(DsdLayout::U8, 4), [0x10, 0x80, 0x11, 0x81, 0x12, 0x82, 0x13, 0x83]);
        assert_eq!(pack(DsdLayout::U8_REV, 2), [r(0x10), r(0x80), r(0x11), r(0x81)]);
        assert_eq!(pack(DsdLayout::U16_BE_REV, 1), [r(0x10), r(0x11), r(0x80), r(0x81)]);
        assert_eq!(pack(DsdLayout::U32_BE_REV, 1), [r(0x10), r(0x11), r(0x12), r(0x13), r(0x80), r(0x81), r(0x82), r(0x83)]);
        assert_eq!(pack(DsdLayout::U32_LE_REV, 1), [r(0x13), r(0x12), r(0x11), r(0x10), r(0x83), r(0x82), r(0x81), r(0x80)]);
    }

    #[test]
    fn wire_equality() {
        let u8_last = DsdLayout { bytes: ByteOrder::OldestLast, ..DsdLayout::U8 };
        assert_ne!(u8_last, DsdLayout::U8);
        assert!(u8_last.wire_eq(DsdLayout::U8));
        assert_eq!(pack(u8_last, 2), pack(DsdLayout::U8, 2));
        assert!(!DsdLayout::U8.wire_eq(DsdLayout::U8_REV));
        assert!(!DsdLayout::U16_BE.wire_eq(DsdLayout::U16_LE));
        // The ten are ten different wires.
        for (i, a) in DsdLayout::ALL.iter().enumerate() {
            for b in &DsdLayout::ALL[i + 1..] {
                assert!(!a.wire_eq(*b), "{} / {}", a.name(), b.name());
            }
        }
    }

    #[test]
    fn rates_idle_and_names() {
        assert_eq!(DsdLayout::U32_BE.frame_rate(DsdRate::DSD64), 88_200);
        assert_eq!(DsdLayout::U32_BE.frame_rate(DsdRate::DSD512), 705_600);
        assert_eq!(DsdLayout::U32_BE.frame_rate(DsdRate::DSD1024_48K), 1_536_000);
        assert_eq!(DsdLayout::U16_LE.frame_rate(DsdRate::DSD64), 176_400);
        assert_eq!(DsdLayout::U8.frame_rate(DsdRate::DSD64), 352_800);
        // The DAC reads 0x69 in time order on every layout.
        for l in DsdLayout::ALL {
            let idle = l.idle();
            let read = if l.bits == BitOrder::OldestLsb { idle.reverse_bits() } else { idle };
            assert_eq!(read, IDLE, "{}", l.name());
        }
        assert_eq!(DsdLayout::U8_REV.idle(), 0x96);
        let names: Vec<String> = DsdLayout::ALL.iter().map(|l| l.name()).collect();
        assert_eq!(names, ["DSD_U32_BE", "DSD_U32_LE", "DSD_U16_BE", "DSD_U16_LE", "DSD_U16_LE bit-reversed", "DSD_U8", "DSD_U8 bit-reversed",
            "DSD_U16_BE bit-reversed", "DSD_U32_BE bit-reversed", "DSD_U32_LE bit-reversed",
        ]);
    }

    /// A transfer starts all idle, so a render that stops short leaves silence, not zeros
    /// (which a DAC plays as a full-scale DC step).
    #[test]
    fn unwritten_bytes_are_idle() {
        for l in DsdLayout::ALL {
            let mut p = NativePacker::new(l, 2);
            let mut data = vec![0u8; 6 * 2 * l.subslot_bytes()];
            let n = p.begin(&mut data);
            p.put(&mut data, 0, 0, 0x0000);
            p.put(&mut data, 0, 1, 0x0000);
            let zeros = data.iter().filter(|&&b| b == 0).count();
            assert_eq!(zeros, 4, "{}: only what was put", l.name());
            assert!(data.iter().all(|&b| b == 0 || b == l.idle()), "{}", l.name());
            assert_eq!(n, 6 * l.subslot_bytes() / 2, "{}", l.name());
        }
    }

    /// One-byte words: transfers of odd lengths carry a byte per channel into the next, and the
    /// DSD stream comes out whole and in order across any split.
    #[test]
    fn eight_bit_carry_across_transfers() {
        for layout in [DsdLayout::U8, DsdLayout::U8_REV] {
            let mut p = NativePacker::new(layout, 2);
            let mut wire = Vec::new();
            let mut next = 0u32; // payload index, both channels
            for frames in [5, 1, 4, 7, 2, 3, 3, 1, 8] {
                let mut data = vec![0u8; frames * 2];
                let n = p.begin(&mut data);
                for i in 0..n {
                    let v = next + i as u32;
                    p.put(&mut data, i, 0, (v * 2) as u16);
                    p.put(&mut data, i, 1, (v * 2 + 1) as u16 | 0x8000);
                }
                next += n as u32;
                wire.extend(data);
            }
            let left: Vec<u8> = wire.iter().step_by(2).map(|&b| layout.wire_byte(b)).collect();
            let right: Vec<u8> = wire.iter().skip(1).step_by(2).map(|&b| layout.wire_byte(b)).collect();
            let want_left: Vec<u8> = (0..next).flat_map(|v| ((v * 2) as u16).to_be_bytes()).collect();
            let want_right: Vec<u8> = (0..next).flat_map(|v| ((v * 2 + 1) as u16 | 0x8000).to_be_bytes()).collect();
            // 34 bytes per channel went out; the 35th payload byte is still carried.
            assert_eq!(left.len(), 34);
            assert_eq!(left, want_left[..34], "{}", layout.name());
            assert_eq!(right, want_right[..34], "{}", layout.name());
        }
    }

    /// Wider words never carry: a transfer holds whole payloads.
    #[test]
    fn wide_words_take_whole_payloads() {
        for l in [DsdLayout::U32_BE, DsdLayout::U32_LE, DsdLayout::U16_LE, DsdLayout::U16_BE] {
            let mut p = NativePacker::new(l, 2);
            for frames in [1, 3, 7] {
                let mut data = vec![0u8; frames * 2 * l.subslot_bytes()];
                assert_eq!(p.begin(&mut data), frames * l.subslot_bytes() / 2);
                assert!(p.carry.is_none());
            }
        }
        // Mono and multichannel interleave the same way.
        let mut p = NativePacker::new(DsdLayout::U32_BE, 6);
        let mut data = vec![0u8; 6 * 4];
        assert_eq!(p.begin(&mut data), 2);
        p.put(&mut data, 1, 5, 0xABCD);
        assert_eq!(&data[20..24], [0x69, 0x69, 0xAB, 0xCD]);
    }

    /// ALSA's DSD formats, packed through our layouts, against ALSA's own definition of each
    /// written out independently: a word holds the DSD bytes as an unsigned integer, the oldest
    /// in its MSB (bit for bit too: the oldest bit is the MSB of the oldest byte), stored in
    /// the format's endianness, channels interleaved word by word.
    #[test]
    fn alsa_formats_pack_as_alsa_defines_them() {
        // Per channel, a DSD bit stream whose bytes are all different, its first bit (the
        // oldest) set and the rest of the first byte clear: 0x80, then 0x01, 0x02…
        let stream = |c: u8, len: usize| -> Vec<u8> { (0..len).map(|i| if i == 0 { 0x80 } else { 0x40 * c + i as u8 }).collect() };
        for (name, layout) in DsdLayout::ALSA {
            let width = layout.subslot_bytes();
            assert_eq!(width, if name == "DSD_U8" { 1 } else if name.starts_with("DSD_U16") { 2 } else { 4 }, "{name}");
            assert_eq!(DsdLayout::from_alsa(name), Some(layout));
            for frames in [1, 2, 5] {
                let bytes = frames * width; // per channel
                let (l, r) = (stream(1, bytes), stream(2, bytes));
                // Ours: payloads (16 bits, oldest in the MSB) through the packer. With 1-byte
                // words an odd count leaves a byte carried: compare what went out.
                let mut p = NativePacker::new(layout, 2);
                let mut data = vec![0u8; frames * 2 * width];
                let n = p.begin(&mut data);
                let payload = |s: &[u8], i: usize| u16::from_be_bytes([s[2 * i], s.get(2 * i + 1).copied().unwrap_or(0)]);
                for i in 0..n {
                    p.put(&mut data, i, 0, payload(&l, i));
                    p.put(&mut data, i, 1, payload(&r, i));
                }
                // ALSA's: each word as an integer, then stored.
                let mut want = Vec::new();
                for f in 0..frames {
                    for s in [&l, &r] {
                        let word = s[f * width..(f + 1) * width].iter().fold(0u32, |w, &b| (w << 8) | u32::from(b));
                        let stored = match name {
                            "DSD_U8" => vec![word as u8],
                            "DSD_U16_BE" => (word as u16).to_be_bytes().to_vec(),
                            "DSD_U16_LE" => (word as u16).to_le_bytes().to_vec(),
                            "DSD_U32_BE" => word.to_be_bytes().to_vec(),
                            "DSD_U32_LE" => word.to_le_bytes().to_vec(),
                            _ => unreachable!(),
                        };
                        want.extend(stored);
                    }
                }
                assert_eq!(data, want, "{name}, {frames} frames");
            }
        }
        // The oldest bit in the MSB, the oldest byte where the endianness says: by hand.
        let one = |layout: DsdLayout| {
            let mut p = NativePacker::new(layout, 1);
            let mut data = vec![0u8; layout.subslot_bytes().max(2)];
            p.begin(&mut data);
            p.put(&mut data, 0, 0, 0x8001);
            data
        };
        assert_eq!(one(DsdLayout::U32_BE)[..2], [0x80, 0x01]);
        assert_eq!(one(DsdLayout::U32_LE)[2..], [0x01, 0x80]);
        assert_eq!(one(DsdLayout::U16_BE), [0x80, 0x01]);
        assert_eq!(one(DsdLayout::U16_LE), [0x01, 0x80]);
        assert_eq!(one(DsdLayout::U8), [0x80, 0x01]);
        assert_eq!(DsdLayout::from_alsa("S32_LE"), None);
        assert!(DsdLayout::ALSA.iter().all(|(_, l)| l.bits == BitOrder::OldestMsb && l.idle() == IDLE));
    }

    /// A reset drops the carry: the next transfer starts idle.
    #[test]
    fn reset_forgets_the_carry() {
        let mut p = NativePacker::new(DsdLayout::U8, 2);
        let mut data = vec![0u8; 2];
        assert_eq!(p.begin(&mut data), 1);
        p.put(&mut data, 0, 0, 0x1234);
        p.put(&mut data, 0, 1, 0x5678);
        assert_eq!(data, [0x12, 0x56]);
        p.reset();
        let mut data = vec![0u8; 2];
        assert_eq!(p.begin(&mut data), 1);
        assert_eq!(data, [IDLE, IDLE]);
    }
}
