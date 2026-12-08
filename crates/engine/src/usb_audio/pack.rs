//! Choosing a stream for a track, and the sample format that writes it on the wire.
//!
//! UAC PCM is little-endian with each sample left-justified in its subslot: 24 bits in a
//! 4-byte subslot are the top 3 bytes, the low byte zero (Frmts10 §2.2, Frmts20 §2.3.1.5).
//! The engine's renderer already writes these layouts ([`OutFormat`]), so a packet is
//! filled by rendering straight into it; this module picks the layout.

use super::dsd::profile::raw_alts;
use super::dsd::{DsdProfile, DsdRate};
use super::{FormatKind, Pacer, StreamAlt, SyncType, UsbAudioError, UsbSpeed};
use crate::output::OutFormat;

/// How the stream's rate is kept.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Feedback {
    /// An asynchronous DAC with a feedback endpoint: we send what it asks for.
    Explicit,
    /// An asynchronous DAC that takes its timing from a capture stream (implicit feedback).
    /// This driver doesn't run that capture stream, and the nominal rate would drift against
    /// the DAC's clock and click, so such alt settings are never played (see
    /// [`UsbAudioError::ImplicitFeedback`]).
    Implicit,
    /// Adaptive or synchronous: the DAC follows the nominal rate we send.
    None,
}

/// How `alt`'s rate is kept, from its descriptors.
pub fn feedback_mode(alt: &StreamAlt) -> Feedback {
    match (alt.endpoint.sync, alt.feedback) {
        (SyncType::Adaptive | SyncType::Synchronous, _) => Feedback::None,
        (_, Some(_)) => Feedback::Explicit,
        (SyncType::Asynchronous, None) => Feedback::Implicit,
        (SyncType::None, None) => Feedback::None,
    }
}

/// An alt setting this driver can keep at the DAC's rate: anything but implicit feedback.
pub(crate) fn playable(alt: &StreamAlt) -> bool {
    feedback_mode(alt) != Feedback::Implicit
}

/// True when there are stereo PCM alts but every one of them needs implicit feedback: the
/// DAC is one this driver can't play yet (rather than one with no stereo PCM at all).
pub(crate) fn only_implicit_feedback(alts: &[StreamAlt]) -> bool {
    let mut stereo = alts.iter().filter(|a| a.format == FormatKind::Pcm && a.channels == 2).peekable();
    stereo.peek().is_some() && stereo.all(|a| !playable(a))
}

/// The engine format that writes `alt`'s PCM bit-exactly, or None for one we don't write
/// (RAW_DATA, other formats, odd subslots).
///
/// A 4-byte subslot always takes `I32 { bits: 32 }`, whatever the resolution: that writer
/// scales to the full 32 bits, so a 16- or 24-bit sample lands left-justified with zeros
/// below, which is the UAC layout. (`I32 { bits: 24 }` would right-justify it, which is
/// what some OS APIs want but not USB.)
#[cfg_attr(
    not(any(target_os = "android", target_os = "linux", test)),
    expect(dead_code, reason = "the usbfs stream that uses it only builds on Linux and Android")
)]
pub(crate) fn out_format_for(alt: &StreamAlt) -> Option<OutFormat> {
    if alt.format != FormatKind::Pcm {
        return None;
    }
    match alt.subslot_bytes {
        2 => Some(OutFormat::I16),
        3 => Some(OutFormat::I24Packed),
        4 => Some(OutFormat::I32 { bits: 32 }),
        _ => None,
    }
}

/// What a track needs from the stream.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Want {
    pub rate: u32,
    /// The source's significant bits (16, 24; 32 for a 32-bit integer source or processing).
    pub source_bits: u32,
    /// DoP: 24-bit words that must reach the DAC untouched.
    pub dop: bool,
}

/// The stereo PCM alt to play `want` on.
///
/// The widest resolution wins, not the narrowest that fits: DACs take 32 bits natively and
/// zero-padded low bits are still bit-perfect, while a 16-bit alt for a 16-bit track gains
/// nothing. (If any alt is at least as wide as the source, the widest is too.) Then the
/// smaller subslot (less bus time for the same bits), then the lower interface and alt
/// number, so the choice is stable. The rate must fit the endpoint's packets, and be one of
/// a UAC 1.0 alt's rates; a UAC 2.0 clock's rates are the caller's to check. Alts that need
/// implicit feedback are left out; a DAC with nothing else is [`UsbAudioError::ImplicitFeedback`].
pub fn choose_alt(alts: &[StreamAlt], speed: UsbSpeed, want: Want) -> Result<&StreamAlt, UsbAudioError> {
    let pcm = || alts.iter().filter(|a| a.format == FormatKind::Pcm);
    if !pcm().any(|a| a.channels == 2)
        && let Some(channels) = pcm().map(|a| a.channels).filter(|&c| c > 2).min()
    {
        return Err(UsbAudioError::MultichannelOnly { channels });
    }
    if only_implicit_feedback(alts) {
        return Err(UsbAudioError::ImplicitFeedback);
    }
    pcm()
        .filter(|a| a.channels == 2)
        .filter(|a| playable(a))
        .filter(|a| a.rates.allows(want.rate))
        .filter(|a| !want.dop || a.bit_resolution >= 24)
        .filter(|a| Pacer::for_alt(a, want.rate, speed).is_ok())
        .max_by_key(|a| {
            (a.bit_resolution, std::cmp::Reverse(a.subslot_bytes), std::cmp::Reverse((a.interface, a.alt_setting)))
        })
        .ok_or(UsbAudioError::NoAlt { rate: want.rate, dop: want.dop })
}

/// The raw (RAW_DATA) alt to play native DSD at `dsd` on, for the DAC's resolved `profile`.
///
/// It is the alt the profile was resolved for or nothing: a DAC with two raw alts may want
/// DSD on one only, so falling back to the other for a rate the first can't carry would play
/// in a layout nobody vouched for. (By interface and number: alt numbers are per interface.)
/// The alt's packets must carry the wire rate (DSD / bits of a subslot); a UAC 2.0 clock's
/// rates are the caller's to check, as for PCM.
pub fn choose_raw_alt<'a>(alts: &'a [StreamAlt], speed: UsbSpeed, dsd: DsdRate, profile: &DsdProfile) -> Result<&'a StreamAlt, UsbAudioError> {
    let rate = profile.layout.frame_rate(dsd);
    raw_alts(alts, profile.layout)
        .find(|a| (a.interface, a.alt_setting) == (profile.interface, profile.alt_setting))
        .filter(|a| a.rates.allows(rate))
        .filter(|a| Pacer::for_alt(a, rate, speed).is_ok())
        .ok_or(UsbAudioError::NoNativeAlt { dsd: dsd.hz() })
}

#[cfg(test)]
mod tests {
    use super::super::{fixtures, parse};
    use super::*;

    fn alt_with(subslot: u8, resolution: u8) -> StreamAlt {
        let mut alt = parse(&fixtures::q7_like()).unwrap().functions[0].streams[0].clone();
        alt.subslot_bytes = subslot;
        alt.bit_resolution = resolution;
        alt
    }

    fn write(alt: &StreamAlt, s: f32) -> Vec<u8> {
        let format = out_format_for(alt).unwrap();
        let mut out = vec![0; format.bytes()];
        format.write(&mut out, s);
        out
    }

    #[test]
    fn formats_per_subslot() {
        assert_eq!(out_format_for(&alt_with(2, 16)), Some(OutFormat::I16));
        assert_eq!(out_format_for(&alt_with(3, 24)), Some(OutFormat::I24Packed));
        assert_eq!(out_format_for(&alt_with(4, 24)), Some(OutFormat::I32 { bits: 32 }));
        assert_eq!(out_format_for(&alt_with(4, 32)), Some(OutFormat::I32 { bits: 32 }));
        assert_eq!(out_format_for(&alt_with(1, 8)), None);
        let mut raw = alt_with(4, 32);
        raw.format = FormatKind::RawData;
        assert_eq!(out_format_for(&raw), None);
    }

    /// Every 16-bit sample comes out as the same integer, left-justified, in each subslot.
    #[test]
    fn sixteen_bit_sources_are_bit_exact() {
        let (s2, s3, s4) = (alt_with(2, 16), alt_with(3, 24), alt_with(4, 32));
        for v in i16::MIN..=i16::MAX {
            let s = f32::from(v) / 32_768.0;
            let le = v.to_le_bytes();
            assert_eq!(write(&s2, s), le);
            assert_eq!(write(&s3, s), [0, le[0], le[1]]);
            assert_eq!(write(&s4, s), [0, 0, le[0], le[1]]);
        }
    }

    /// Every 24-bit sample has identical bits in a 3-byte subslot and in the top of a 4-byte
    /// one, with a zero low byte.
    #[test]
    fn twenty_four_bit_sources_are_bit_exact() {
        let (s3, s4) = (alt_with(3, 24), alt_with(4, 24));
        let (f3, f4) = (out_format_for(&s3).unwrap(), out_format_for(&s4).unwrap());
        let (mut b3, mut b4) = ([0u8; 3], [0u8; 4]);
        for v in -(1i32 << 23)..(1i32 << 23) {
            let s = v as f32 / 8_388_608.0;
            f3.write(&mut b3, s);
            f4.write(&mut b4, s);
            assert_eq!(b3, v.to_le_bytes()[..3], "{v}");
            assert_eq!(b4[0], 0, "{v}");
            assert_eq!(b4[1..], b3, "{v}");
        }
    }

    /// A 32-bit source reaches the renderer as f32, so only values f32 holds exactly (24
    /// significant bits at any position) can survive; those do, in a 4-byte subslot.
    #[test]
    fn thirty_two_bit_sources_keep_what_f32_holds() {
        let s4 = alt_with(4, 32);
        let mut x = 0x2545_F491u32;
        for _ in 0..100_000 {
            x ^= x << 13;
            x ^= x >> 17;
            x ^= x << 5;
            let mantissa = (x & 0x00FF_FFFF) as i32 - (1 << 23);
            let v = mantissa << ((x >> 24) & 7);
            assert_eq!(write(&s4, v as f32 / 2_147_483_648.0), v.to_le_bytes(), "{v:#x}");
        }
        assert_eq!(write(&s4, -1.0), i32::MIN.to_le_bytes());
        // Full scale positive clamps to the largest value rather than wrapping.
        assert_eq!(write(&s4, 1.0), i32::MAX.to_le_bytes());
    }

    /// DoP words go out with the marker in the top byte of either subslot.
    #[test]
    fn dop_words_left_justified() {
        let word = 0x05_1234u32;
        let mut b3 = [0u8; 3];
        out_format_for(&alt_with(3, 24)).unwrap().write_dop(&mut b3, word);
        assert_eq!(b3, [0x34, 0x12, 0x05]);
        let mut b4 = [0u8; 4];
        out_format_for(&alt_with(4, 24)).unwrap().write_dop(&mut b4, word);
        assert_eq!(b4, [0x00, 0x34, 0x12, 0x05]);
    }

    #[test]
    fn chooses_the_widest_alt() {
        let dev = parse(&fixtures::q7_like()).unwrap();
        let alts = &dev.functions[0].streams;
        let pick = |rate, source_bits, dop| {
            choose_alt(alts, UsbSpeed::High, Want { rate, source_bits, dop }).map(|a| a.alt_setting)
        };
        // Alt 3 is 32-bit in 4 bytes: the widest, for any source, at any rate up to 768 kHz.
        assert_eq!(pick(44_100, 16, false), Ok(3));
        assert_eq!(pick(768_000, 24, false), Ok(3));
        assert_eq!(pick(176_400, 24, true), Ok(3));
        // On full speed 768 kHz can't fit the packets.
        assert_eq!(
            choose_alt(alts, UsbSpeed::Full, Want { rate: 768_000, source_bits: 24, dop: false }),
            Err(UsbAudioError::NoAlt { rate: 768_000, dop: false })
        );

        // UAC 1.0 rates come from the alt: the 24-bit alt lists up to 96 kHz, the 16-bit one
        // is continuous to 96 kHz.
        let dev = parse(&fixtures::uac1_async_24bit()).unwrap();
        let alts = &dev.functions[0].streams;
        let pick = |rate, source_bits, dop| {
            choose_alt(alts, UsbSpeed::Full, Want { rate, source_bits, dop }).map(|a| a.alt_setting)
        };
        assert_eq!(pick(96_000, 16, false), Ok(1));
        assert_eq!(pick(88_200, 24, true), Ok(1));
        // 64 kHz isn't in the 24-bit alt's list but is in the 16-bit alt's range.
        assert_eq!(pick(64_000, 24, false), Ok(2));
        assert_eq!(pick(64_000, 24, true), Err(UsbAudioError::NoAlt { rate: 64_000, dop: true }));
        assert_eq!(pick(192_000, 16, false), Err(UsbAudioError::NoAlt { rate: 192_000, dop: false }));

        // A 16-bit dongle: no DoP, and only its two rates.
        let dev = parse(&fixtures::uac1_adaptive_dongle()).unwrap();
        let alts = &dev.functions[0].streams;
        let want = |rate, dop| Want { rate, source_bits: 24, dop };
        assert_eq!(choose_alt(alts, UsbSpeed::Full, want(48_000, false)).map(|a| a.bit_resolution), Ok(16));
        assert!(choose_alt(alts, UsbSpeed::Full, want(48_000, true)).is_err());
        assert!(choose_alt(alts, UsbSpeed::Full, want(96_000, false)).is_err());

        // Same resolution in 3 and 4 bytes: the 3-byte one, less bus time.
        let mut alts = vec![alt_with(4, 24), alt_with(3, 24)];
        alts[1].alt_setting = 2;
        let want = Want { rate: 96_000, source_bits: 24, dop: false };
        assert_eq!(choose_alt(&alts, UsbSpeed::High, want).map(|a| a.alt_setting), Ok(2));
    }

    /// An asynchronous alt without a feedback endpoint is never chosen: a DAC with both kinds
    /// plays on the explicit ones, one with only that kind is refused as such. Adaptive and
    /// synchronous alts need no feedback and stay.
    #[test]
    fn implicit_feedback_alts_are_left_out() {
        let dev = parse(&fixtures::q7_like()).unwrap();
        let mut alts = dev.functions[0].streams.clone();
        let want = Want { rate: 96_000, source_bits: 24, dop: false };
        assert_eq!(choose_alt(&alts, UsbSpeed::High, want).map(|a| a.alt_setting), Ok(3));
        assert!(alts.iter().filter(|a| a.format == FormatKind::Pcm).all(|a| feedback_mode(a) == Feedback::Explicit));

        // Alt 3 loses its feedback endpoint: the next widest, alt 1 (24 bits), plays.
        let three = alts.iter().position(|a| a.alt_setting == 3).unwrap();
        alts[three].feedback = None;
        assert_eq!(feedback_mode(&alts[three]), Feedback::Implicit);
        assert_eq!(choose_alt(&alts, UsbSpeed::High, want).map(|a| a.alt_setting), Ok(1));
        assert!(!only_implicit_feedback(&alts));

        // Every alt loses it: refused, for PCM and for DoP alike.
        alts.iter_mut().for_each(|a| a.feedback = None);
        assert!(only_implicit_feedback(&alts));
        assert_eq!(choose_alt(&alts, UsbSpeed::High, want), Err(UsbAudioError::ImplicitFeedback));
        assert_eq!(choose_alt(&alts, UsbSpeed::High, Want { dop: true, ..want }), Err(UsbAudioError::ImplicitFeedback));

        // The same alts made adaptive, or synchronous: the nominal rate is right, they play.
        for sync in [SyncType::Adaptive, SyncType::Synchronous] {
            alts.iter_mut().for_each(|a| a.endpoint.sync = sync);
            assert_eq!(feedback_mode(&alts[three]), Feedback::None);
            assert_eq!(choose_alt(&alts, UsbSpeed::High, want).map(|a| a.alt_setting), Ok(3));
        }

        // No stereo PCM at all is not an implicit-feedback DAC.
        assert!(!only_implicit_feedback(&[]));
    }

    #[test]
    fn multichannel_only_is_reported() {
        let dev = parse(&fixtures::uac2_eight_channel()).unwrap();
        let want = Want { rate: 48_000, source_bits: 24, dop: false };
        assert_eq!(
            choose_alt(&dev.functions[0].streams, UsbSpeed::High, want),
            Err(UsbAudioError::MultichannelOnly { channels: 8 })
        );
    }

    /// The Q7's raw alt (3, 4-byte subslots, 776-byte packets at high speed) carries DSD64 to
    /// DSD512 in both families as U32; DSD1024 needs 1411 bytes a microframe and doesn't fit.
    /// The profile's alt is the answer or nothing.
    #[test]
    fn raw_alt_per_rate() {
        use super::super::dsd::{DsdLayout, resolve};
        let alts = parse(&fixtures::q7_real()).unwrap().functions[0].streams.clone();
        let q7 = resolve(0x2972, 0x0047, 0x0104, &alts, None, None).profile.unwrap();
        let pick = |speed, dsd, p: &DsdProfile| choose_raw_alt(&alts, speed, dsd, p).map(|a| (a.interface, a.alt_setting));
        let no = |dsd: DsdRate| Err(UsbAudioError::NoNativeAlt { dsd: dsd.hz() });
        for dsd in [DsdRate::DSD64, DsdRate::DSD128, DsdRate::DSD256, DsdRate::DSD512, DsdRate::DSD512_48K] {
            assert_eq!(pick(UsbSpeed::High, dsd, &q7), Ok((1, 3)), "{dsd}");
            assert_eq!(pick(UsbSpeed::High, dsd, &DsdProfile { layout: DsdLayout::U32_LE, ..q7 }), Ok((1, 3)), "{dsd}");
        }
        assert_eq!(pick(UsbSpeed::High, DsdRate::DSD1024, &q7), no(DsdRate::DSD1024));
        // No 2-byte raw alt; alt 4 is PCM; the same number on another interface isn't it.
        assert_eq!(pick(UsbSpeed::High, DsdRate::DSD64, &DsdProfile { layout: DsdLayout::U16_BE, ..q7 }), no(DsdRate::DSD64));
        assert_eq!(pick(UsbSpeed::High, DsdRate::DSD64, &DsdProfile { alt_setting: 4, ..q7 }), no(DsdRate::DSD64));
        assert_eq!(pick(UsbSpeed::High, DsdRate::DSD64, &DsdProfile { interface: 2, ..q7 }), no(DsdRate::DSD64));
        // At full speed one packet a millisecond: DSD64 (352.8 B) fits 776 bytes, DSD128 doesn't.
        assert_eq!(pick(UsbSpeed::Full, DsdRate::DSD64, &q7), Ok((1, 3)));
        assert!(pick(UsbSpeed::Full, DsdRate::DSD128, &q7).is_err());
        assert_eq!(UsbAudioError::NoNativeAlt { dsd: DsdRate::DSD1024.hz() }.to_string(), "no native DSD stream at DSD1024");

        // A raw alt that needs implicit feedback is never one.
        let mut implicit = alts.clone();
        implicit.iter_mut().for_each(|a| a.feedback = None);
        assert!(choose_raw_alt(&implicit, UsbSpeed::High, DsdRate::DSD64, &q7).is_err());
    }
}
