//! How many frames go into each isochronous packet.
//!
//! An isochronous OUT endpoint takes one packet every 2^(bInterval-1) (micro)frames, and the
//! packet's size is the rate: 44.1 kHz on high speed is 5.5125 frames per microframe, sent
//! as 5s and 6s in the right proportion. Adaptive and synchronous DACs follow whatever we
//! send, so we send the nominal rate, exactly, with an integer accumulator. Asynchronous
//! DACs run their own clock and report it on a feedback endpoint (USB 2.0 §5.12.4.2); we
//! then send what they ask for, so their buffer neither runs dry nor overflows.
//!
//! Everything per packet is integer arithmetic on fixed-size state: no allocation, no
//! floats, safe to call from the realtime streaming thread.

use super::{StreamAlt, UsbAudioError, UsbSpeed};

/// Feedback shifts we'll consider when guessing its format (see [`FeedbackDecoder::push`]).
const MAX_SHIFT: i32 = 4;

/// The nominal rate in samples per (micro)frame, as 16.16 fixed point: the unit feedback
/// values are brought to.
pub fn nominal_q16(rate: u32, speed: UsbSpeed) -> u32 {
    let fps = u64::from(speed.frames_per_second());
    (((u64::from(rate) << 16) + fps / 2) / fps) as u32
}

/// Turns feedback endpoint packets into samples per (micro)frame, 16.16.
///
/// The spec says 10.14 in 3 bytes per 1 ms frame on full speed and 16.16 in 4 bytes per
/// 125 µs microframe on high speed, but devices get it wrong both ways (3 bytes on high
/// speed, 16.16 per frame, …). Like Linux's snd-usb-audio (`snd_usb_handle_sync_urb`), the
/// first value decides the format: it is shifted left or right a bit at a time until it lies
/// within −25 % / +50 % of the nominal rate, and that shift is kept for later values. A value
/// is then believed only within −12.5 % / +25 % of nominal; anything else is ignored (the
/// last good value stays) and the next value guesses the format again, in case the guess
/// was wrong.
#[derive(Debug, Clone)]
pub struct FeedbackDecoder {
    nominal: u32,
    shift: Option<i32>,
    value: Option<u32>,
}

impl FeedbackDecoder {
    pub fn new(rate: u32, speed: UsbSpeed) -> Self {
        Self { nominal: nominal_q16(rate, speed), shift: None, value: None }
    }

    /// The last value believed, 16.16 samples per (micro)frame.
    pub fn value(&self) -> Option<u32> {
        self.value
    }

    /// Read one feedback packet. Returns the new value when it is believed, for
    /// [`Pacer::set_feedback`]; None when the packet is short, zero or implausible.
    pub fn push(&mut self, packet: &[u8]) -> Option<u32> {
        // As Linux: under 3 bytes is no value; 3 bytes is 24 bits; 4 bytes uses 28 bits.
        let raw = match packet {
            [a, b, c] => u32::from_le_bytes([*a, *b, *c, 0]),
            [a, b, c, d, ..] => u32::from_le_bytes([*a, *b, *c, *d]) & 0x0FFF_FFFF,
            _ => return None,
        };
        // Zero is no value; a zero rate (nothing playing) has nothing to compare with.
        if raw == 0 || self.nominal == 0 {
            return None;
        }
        let nominal = u64::from(self.nominal);
        let shift = match self.shift {
            Some(s) => s,
            None => {
                let (mut f, mut s) = (u64::from(raw), 0);
                while f < nominal - nominal / 4 && s <= MAX_SHIFT {
                    f <<= 1;
                    s += 1;
                }
                while f > nominal + nominal / 2 && s >= -MAX_SHIFT {
                    f >>= 1;
                    s -= 1;
                }
                if s.abs() > MAX_SHIFT {
                    return None;
                }
                s
            }
        };
        let f = if shift >= 0 { u64::from(raw) << shift } else { u64::from(raw) >> -shift };
        if f >= nominal - nominal / 8 && f <= nominal + nominal / 4 {
            self.shift = Some(shift);
            self.value = Some(f as u32);
            self.value
        } else {
            self.shift = None;
            None
        }
    }
}

/// Frames per isochronous packet, with a fractional accumulator so the long-run average is
/// exactly the rate: `num / den` frames per packet, the remainder carried.
#[derive(Debug, Clone)]
pub struct Pacer {
    num: u64,
    den: u64,
    acc: u64,
    nominal_num: u64,
    nominal_den: u64,
    /// bInterval − 1: a packet spans 2^shift (micro)frames.
    shift: u32,
    max_frames: u32,
    frame_us: u32,
}

impl Pacer {
    /// Pace `rate` on an endpoint with this `interval` (bInterval) and room for `max_frames`
    /// frames per packet. Fails when the rate can't fit the packets at all.
    pub fn new(rate: u32, speed: UsbSpeed, interval: u8, max_frames: u32) -> Result<Self, UsbAudioError> {
        if !(1..=16).contains(&interval) {
            return Err(UsbAudioError::BadInterval(interval));
        }
        let shift = u32::from(interval - 1);
        let num = u64::from(rate) << shift;
        let den = u64::from(speed.frames_per_second());
        let need = num.div_ceil(den);
        if need > u64::from(max_frames) {
            return Err(UsbAudioError::PacketTooSmall { rate, need: need as u32, room: max_frames });
        }
        Ok(Self {
            num,
            den,
            acc: 0,
            nominal_num: num,
            nominal_den: den,
            shift,
            max_frames,
            frame_us: 1_000_000 / speed.frames_per_second(),
        })
    }

    /// [`Pacer::new`] for a stream alt's data endpoint.
    pub fn for_alt(alt: &StreamAlt, rate: u32, speed: UsbSpeed) -> Result<Self, UsbAudioError> {
        Self::new(rate, speed, alt.endpoint.interval, alt.max_frames_per_packet())
    }

    /// Frames for the next packet.
    pub fn next_frames(&mut self) -> u32 {
        self.acc += self.num;
        let n = (self.acc / self.den).min(u64::from(self.max_frames));
        self.acc -= n * self.den;
        // A device asking for more than the endpoint carries is owed at most one packet;
        // a debt that grew without end would come out as a burst later.
        self.acc = self.acc.min(u64::from(self.max_frames) * self.den);
        n as u32
    }

    /// Follow the device's clock: `q16` samples per (micro)frame, from [`FeedbackDecoder`].
    pub fn set_feedback(&mut self, q16: u32) {
        self.retime(u64::from(q16) << self.shift, 1 << 16);
    }

    /// Back to the nominal rate (feedback lost, or the stream restarted).
    pub fn clear_feedback(&mut self) {
        self.retime(self.nominal_num, self.nominal_den);
    }

    /// Change the per-packet rate, keeping the fraction of a frame already accumulated.
    fn retime(&mut self, num: u64, den: u64) {
        if den != self.den {
            self.acc = self.acc * den / self.den;
            self.den = den;
        }
        self.num = num;
    }

    /// Most frames a packet will ever carry.
    pub fn max_frames(&self) -> u32 {
        self.max_frames
    }

    /// Time one packet covers, in µs.
    pub fn packet_period_us(&self) -> u32 {
        self.frame_us << self.shift
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const HIGH_SPEED_RATES: [u32; 10] =
        [44_100, 48_000, 88_200, 96_000, 176_400, 192_000, 352_800, 384_000, 705_600, 768_000];

    /// Over whole seconds the frames sent equal the rate exactly, every packet is the floor or
    /// the ceiling of the mean, and the running total never strays a frame from ideal.
    fn check_exact(rate: u32, speed: UsbSpeed, interval: u8) {
        let packets_per_sec = u64::from(speed.frames_per_second()) >> (interval - 1);
        let per_packet = (u64::from(rate) << (interval - 1)) as f64 / speed.frames_per_second() as f64;
        let room = per_packet.ceil() as u32;
        let mut p = Pacer::new(rate, speed, interval, room).unwrap();
        let (lo, hi) = (per_packet.floor() as u32, room);
        let mut sent = 0u64;
        for i in 1..=packets_per_sec * 3 {
            let n = p.next_frames();
            assert!(n == lo || n == hi, "{rate} Hz: packet of {n}, expected {lo} or {hi}");
            sent += u64::from(n);
            let ideal = i as f64 * per_packet;
            assert!((sent as f64 - ideal).abs() < 1.0, "{rate} Hz drifted at packet {i}");
        }
        assert_eq!(sent, u64::from(rate) * 3, "{rate} Hz over 3 s");
    }

    #[test]
    fn nominal_rates_are_exact() {
        for rate in HIGH_SPEED_RATES {
            check_exact(rate, UsbSpeed::High, 1);
        }
        for rate in [44_100, 48_000, 96_000] {
            check_exact(rate, UsbSpeed::Full, 1);
        }
        // A packet every 8 microframes is one per millisecond.
        check_exact(44_100, UsbSpeed::High, 4);
        check_exact(384_000, UsbSpeed::High, 2);
    }

    #[test]
    fn cd_rate_on_high_speed() {
        let mut p = Pacer::new(44_100, UsbSpeed::High, 1, 6).unwrap();
        let first: Vec<u32> = (0..6).map(|_| p.next_frames()).collect();
        assert_eq!(first, [5, 6, 5, 6, 5, 6]);
        // 5.5125 per microframe: 4100 sixes in each 8000 packets (the first six are above).
        let sixes = 3 + (6..8000).filter(|_| p.next_frames() == 6).count();
        assert_eq!(sixes, 4100);
        assert_eq!(p.packet_period_us(), 125);
        assert_eq!(Pacer::new(44_100, UsbSpeed::Full, 1, 45).unwrap().packet_period_us(), 1000);
    }

    #[test]
    fn refuses_what_cannot_fit() {
        assert!(Pacer::new(768_000, UsbSpeed::High, 1, 96).is_ok());
        assert_eq!(
            Pacer::new(768_000, UsbSpeed::High, 1, 95).unwrap_err(),
            UsbAudioError::PacketTooSmall { rate: 768_000, need: 96, room: 95 }
        );
        assert_eq!(Pacer::new(44_100, UsbSpeed::High, 1, 5).unwrap_err().to_string(), "44100 Hz needs 6 frames per packet; the endpoint takes 5");
        assert_eq!(Pacer::new(48_000, UsbSpeed::High, 0, 8).unwrap_err(), UsbAudioError::BadInterval(0));
        assert_eq!(Pacer::new(48_000, UsbSpeed::High, 17, 8).unwrap_err(), UsbAudioError::BadInterval(17));
    }

    /// A DAC whose clock runs 0.1 % fast gets 0.1 % more frames, and the switch from nominal
    /// keeps every packet within one frame of the rate.
    #[test]
    fn follows_feedback() {
        let fast = (f64::from(nominal_q16(48_000, UsbSpeed::High)) * 1.001).round() as u32;
        let mut p = Pacer::new(48_000, UsbSpeed::High, 1, 7).unwrap();
        for _ in 0..1000 {
            assert_eq!(p.next_frames(), 6);
        }
        p.set_feedback(fast);
        let packets = 80_000u64;
        let sent: u64 = (0..packets).map(|_| u64::from(p.next_frames())).sum();
        let want = packets as f64 * f64::from(fast) / 65_536.0;
        assert!((sent as f64 - want).abs() < 1.0, "sent {sent}, want {want}");
        p.clear_feedback();
        assert_eq!((0..8000).map(|_| p.next_frames()).sum::<u32>(), 48_000);

        // Slow, on a packet every 2 microframes: 2 × 5.5 = 11 frames, slightly fewer.
        let slow = (f64::from(nominal_q16(44_000, UsbSpeed::High)) * 0.999) as u32;
        let mut p = Pacer::new(44_000, UsbSpeed::High, 2, 12).unwrap();
        p.set_feedback(slow);
        let sent: u64 = (0..40_000).map(|_| u64::from(p.next_frames())).sum();
        let want = 40_000.0 * 2.0 * f64::from(slow) / 65_536.0;
        assert!((sent as f64 - want).abs() < 1.0);
    }

    /// Feedback asking for more than fits: packets stay full-size, the debt stays bounded.
    #[test]
    fn clamps_to_the_packet() {
        let mut p = Pacer::new(48_000, UsbSpeed::High, 1, 6).unwrap();
        p.set_feedback(7 << 16);
        for _ in 0..10_000 {
            assert_eq!(p.next_frames(), 6);
        }
        // Back to nominal: one packet of debt at most, then the plain rate.
        p.clear_feedback();
        let sent: u32 = (0..8000).map(|_| p.next_frames()).sum();
        assert!((48_000..=48_006).contains(&sent), "{sent}");
    }

    #[test]
    fn feedback_formats() {
        // High speed, 16.16 per microframe (the spec): 6.0 at 48 kHz.
        let mut d = FeedbackDecoder::new(48_000, UsbSpeed::High);
        assert_eq!(d.push(&(6u32 << 16).to_le_bytes()), Some(6 << 16));
        assert_eq!(d.push(&((6u32 << 16) + 66).to_le_bytes()), Some((6 << 16) + 66));

        // High speed, 10.14 in 3 bytes: shifted left 2.
        let mut d = FeedbackDecoder::new(48_000, UsbSpeed::High);
        let v = (6u32 << 14) + 5;
        assert_eq!(d.push(&v.to_le_bytes()[..3]), Some(v << 2));

        // High speed, 16.16 per 1 ms frame (8 × too big): shifted right 3.
        let mut d = FeedbackDecoder::new(44_100, UsbSpeed::High);
        let v = (44.1 * 65_536.0) as u32;
        assert_eq!(d.push(&v.to_le_bytes()), Some(v >> 3));

        // Full speed, 10.14 in 3 bytes (the spec): 44.1 × 2^14, brought to 16.16.
        let mut d = FeedbackDecoder::new(44_100, UsbSpeed::Full);
        let v = (44.1 * 16_384.0) as u32;
        assert_eq!(d.push(&v.to_le_bytes()[..3]), Some(v << 2));
        // The format, once learned, is kept.
        assert_eq!(d.push(&(v + 1).to_le_bytes()[..3]), Some((v + 1) << 2));

        // Full speed, 16.16 in 4 bytes: taken as is.
        let mut d = FeedbackDecoder::new(96_000, UsbSpeed::Full);
        assert_eq!(d.push(&(96u32 << 16).to_le_bytes()), Some(96 << 16));
    }

    #[test]
    fn implausible_feedback_is_ignored() {
        let mut d = FeedbackDecoder::new(48_000, UsbSpeed::High);
        assert_eq!(d.push(&[]), None);
        assert_eq!(d.push(&[1, 2]), None);
        assert_eq!(d.push(&[0, 0, 0, 0]), None);
        assert_eq!(d.value(), None);
        let good = 6u32 << 16;
        assert_eq!(d.push(&good.to_le_bytes()), Some(good));
        // 30 % fast, then 20 % slow: neither believed, the last good value stays.
        assert_eq!(d.push(&((good as f64 * 1.3) as u32).to_le_bytes()), None);
        assert_eq!(d.push(&((good as f64 * 0.8) as u32).to_le_bytes()), None);
        assert_eq!(d.value(), Some(good));
        // After a rejection the format is guessed again: a 10.14 value is now understood.
        let v = 6u32 << 14;
        assert_eq!(d.push(&v.to_le_bytes()[..3]), Some(v << 2));
        // Values only the top nibble of could change are masked to 28 bits, as Linux does.
        assert_eq!(d.push(&(0xF000_0000u32 | (6 << 14)).to_le_bytes()), Some(6 << 16));
        // Far-off garbage can't make the shift search run away.
        let mut d = FeedbackDecoder::new(48_000, UsbSpeed::High);
        assert_eq!(d.push(&[1, 0, 0, 0]), None);
        assert_eq!(d.push(&[0xFF, 0xFF, 0xFF, 0x0F]), None);
        assert_eq!(FeedbackDecoder::new(0, UsbSpeed::High).push(&[1, 0, 0]), None);
    }
}
