//! USB Audio class control requests, as plain data, and parsers for their answers.
//!
//! A [`ControlRequest`] is the SETUP packet of a control transfer on endpoint 0 (USB 2.0
//! §9.3) plus its data stage: what the usbfs `USBDEVFS_CONTROL` ioctl (or Android's
//! `controlTransfer`) takes. Building and parsing are kept apart from sending so the byte
//! encodings can be checked against the specifications here.
//!
//! Encodings (UAC 1.0 §5.2.1, UAC 2.0 §5.2.2):
//! - bmRequestType: bit 7 direction (1 = device to host), bits 6..5 type (01 = class),
//!   bits 4..0 recipient (1 = interface, 2 = endpoint).
//! - Entity requests (clocks, units, terminals) go to the AudioControl interface:
//!   wIndex = entity id << 8 | interface number, wValue = control selector << 8 | channel.
//! - Endpoint requests (UAC 1.0 sampling frequency): wIndex = endpoint address,
//!   wValue = control selector << 8.

use super::UsbAudioError;
use crate::rate::RateRange;

/// Class request to an interface, host to device / device to host.
const SET_INTERFACE: u8 = 0x21;
const GET_INTERFACE: u8 = 0xA1;
/// Class request to an endpoint, host to device / device to host.
const SET_ENDPOINT: u8 = 0x22;
const GET_ENDPOINT: u8 = 0xA2;

/// Volume value meaning silence (−∞ dB), in both versions (UAC 1.0 §5.2.2.4.3.2,
/// UAC 2.0 §5.2.5.7.2).
pub const VOLUME_SILENCE: i16 = i16::MIN;

/// The data stage of a request.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Data {
    /// Device to host: read `len` bytes.
    In { len: u16 },
    /// Host to device: the first `len` bytes of `bytes`.
    Out { bytes: [u8; 4], len: u8 },
}

/// One class control request: the SETUP fields and the data stage.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ControlRequest {
    pub request_type: u8,
    pub request: u8,
    pub value: u16,
    pub index: u16,
    pub data: Data,
}

impl ControlRequest {
    /// wLength.
    pub fn length(&self) -> u16 {
        match self.data {
            Data::In { len } => len,
            Data::Out { len, .. } => u16::from(len),
        }
    }

    /// The bytes to send, for a host-to-device request (empty otherwise).
    pub fn out_bytes(&self) -> &[u8] {
        match &self.data {
            Data::Out { bytes, len } => &bytes[..usize::from(*len)],
            Data::In { .. } => &[],
        }
    }
}

fn entity_index(entity: u8, interface: u8) -> u16 {
    u16::from(entity) << 8 | u16::from(interface)
}

fn out(le: &[u8]) -> Data {
    let mut bytes = [0; 4];
    bytes[..le.len()].copy_from_slice(le);
    Data::Out { bytes, len: le.len() as u8 }
}

fn need(answer: &[u8], n: usize) -> Result<&[u8], UsbAudioError> {
    answer.get(..n).ok_or(UsbAudioError::ShortResponse { need: n, got: answer.len() })
}

/// A 1-byte boolean answer (mute, clock validity).
pub fn parse_bool(answer: &[u8]) -> Result<bool, UsbAudioError> {
    Ok(need(answer, 1)?[0] != 0)
}

/// A 1-byte answer (clock selector pin).
pub fn parse_u8(answer: &[u8]) -> Result<u8, UsbAudioError> {
    Ok(need(answer, 1)?[0])
}

/// A 2-byte signed answer (volume CUR, and UAC 1.0 MIN / MAX / RES).
pub fn parse_i16(answer: &[u8]) -> Result<i16, UsbAudioError> {
    let b = need(answer, 2)?;
    Ok(i16::from_le_bytes([b[0], b[1]]))
}

/// A volume value in dB, or None for silence. Both versions count in 1/256 dB.
pub fn volume_to_db(raw: i16) -> Option<f64> {
    (raw != VOLUME_SILENCE).then(|| f64::from(raw) / 256.0)
}

/// The volume value nearest to `db`, within ±127.996 dB; −∞ gives silence.
pub fn db_to_volume(db: f64) -> i16 {
    if db == f64::NEG_INFINITY {
        return VOLUME_SILENCE;
    }
    // NaN casts to 0 (0 dB): harmless.
    (db * 256.0).round().clamp(-32767.0, 32767.0) as i16
}

/// One subrange of a UAC 2.0 layout-3 RANGE answer, in Hz.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FreqRange {
    pub min: u32,
    pub max: u32,
    /// Step between rates; 0 for a single rate or a continuous range.
    pub res: u32,
}

impl FreqRange {
    pub fn contains(&self, rate: u32) -> bool {
        (self.min..=self.max).contains(&rate) && (self.res == 0 || (rate - self.min).is_multiple_of(self.res))
    }
}

/// Stepped subranges with more steps than this are offered as a continuous range instead;
/// the rate policy then picks the standard rates inside it.
const MAX_LISTED_STEPS: u32 = 64;

/// A clock's rates in the form the rate policy ([`crate::rate`]) takes.
pub fn rate_ranges(ranges: &[FreqRange]) -> Vec<RateRange> {
    let mut out = Vec::new();
    for r in ranges.iter().filter(|r| r.min <= r.max) {
        let steps = (r.max - r.min).checked_div(r.res).unwrap_or(0);
        if r.res == 0 || r.min == r.max || steps > MAX_LISTED_STEPS {
            out.push(RateRange { min: f64::from(r.min), max: f64::from(r.max) });
        } else {
            out.extend((0..=steps).map(|i| RateRange::exact(f64::from(r.min + i * r.res))));
        }
    }
    out
}

/// One subrange of a UAC 2.0 layout-2 RANGE answer (volume), in 1/256 dB.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct VolumeRange {
    pub min: i16,
    pub max: i16,
    pub res: i16,
}

/// UAC 1.0 requests (`audio10.pdf`).
pub mod uac1 {
    use super::*;

    // Request codes, A.9.
    const SET_CUR: u8 = 0x01;
    const GET_CUR: u8 = 0x81;
    const GET_MIN: u8 = 0x82;
    const GET_MAX: u8 = 0x83;
    const GET_RES: u8 = 0x84;
    // Endpoint control selectors, A.10.6.
    const SAMPLING_FREQ_CONTROL: u8 = 0x01;
    // Feature unit control selectors, A.10.2.
    const MUTE_CONTROL: u8 = 0x01;
    const VOLUME_CONTROL: u8 = 0x02;

    /// Which volume attribute a GET asks for (§5.2.2.4.3.2).
    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum VolumeAttr {
        Cur,
        Min,
        Max,
        Res,
    }

    /// SET_CUR of the endpoint's sampling frequency (§5.2.3.2.3.1): 3 bytes, in Hz.
    pub fn set_sam_freq(endpoint: u8, rate: u32) -> ControlRequest {
        ControlRequest {
            request_type: SET_ENDPOINT,
            request: SET_CUR,
            value: u16::from(SAMPLING_FREQ_CONTROL) << 8,
            index: u16::from(endpoint),
            data: out(&rate.to_le_bytes()[..3]),
        }
    }

    /// GET_CUR of the endpoint's sampling frequency (§5.2.3.2.3.1).
    pub fn get_sam_freq(endpoint: u8) -> ControlRequest {
        ControlRequest {
            request_type: GET_ENDPOINT,
            request: GET_CUR,
            value: u16::from(SAMPLING_FREQ_CONTROL) << 8,
            index: u16::from(endpoint),
            data: Data::In { len: 3 },
        }
    }

    /// The 3-byte rate a GET_CUR answers.
    pub fn parse_sam_freq(answer: &[u8]) -> Result<u32, UsbAudioError> {
        let b = need(answer, 3)?;
        Ok(u32::from_le_bytes([b[0], b[1], b[2], 0]))
    }

    /// GET_CUR of a feature unit channel's mute (§5.2.2.4.3.1): 1 byte.
    pub fn get_mute(unit: u8, channel: u8, interface: u8) -> ControlRequest {
        ControlRequest {
            request_type: GET_INTERFACE,
            request: GET_CUR,
            value: u16::from(MUTE_CONTROL) << 8 | u16::from(channel),
            index: entity_index(unit, interface),
            data: Data::In { len: 1 },
        }
    }

    pub fn set_mute(unit: u8, channel: u8, interface: u8, mute: bool) -> ControlRequest {
        ControlRequest {
            request_type: SET_INTERFACE,
            request: SET_CUR,
            value: u16::from(MUTE_CONTROL) << 8 | u16::from(channel),
            index: entity_index(unit, interface),
            data: out(&[u8::from(mute)]),
        }
    }

    /// GET_CUR / MIN / MAX / RES of a feature unit channel's volume (§5.2.2.4.3.2): 2 bytes,
    /// read with [`parse_i16`].
    pub fn get_volume(unit: u8, channel: u8, interface: u8, attr: VolumeAttr) -> ControlRequest {
        ControlRequest {
            request_type: GET_INTERFACE,
            request: match attr {
                VolumeAttr::Cur => GET_CUR,
                VolumeAttr::Min => GET_MIN,
                VolumeAttr::Max => GET_MAX,
                VolumeAttr::Res => GET_RES,
            },
            value: u16::from(VOLUME_CONTROL) << 8 | u16::from(channel),
            index: entity_index(unit, interface),
            data: Data::In { len: 2 },
        }
    }

    pub fn set_volume(unit: u8, channel: u8, interface: u8, raw: i16) -> ControlRequest {
        ControlRequest {
            request_type: SET_INTERFACE,
            request: SET_CUR,
            value: u16::from(VOLUME_CONTROL) << 8 | u16::from(channel),
            index: entity_index(unit, interface),
            data: out(&raw.to_le_bytes()),
        }
    }
}

/// UAC 2.0 requests (`Audio20 final.pdf`). All go to the AudioControl interface.
pub mod uac2 {
    use super::*;

    // Request codes, A.14: the direction bit of bmRequestType says GET or SET.
    const CUR: u8 = 0x01;
    const RANGE: u8 = 0x02;
    // Clock source control selectors, A.17.1.
    const CS_SAM_FREQ_CONTROL: u8 = 0x01;
    const CS_CLOCK_VALID_CONTROL: u8 = 0x02;
    // Clock selector control selector, A.17.2.
    const CX_CLOCK_SELECTOR_CONTROL: u8 = 0x01;
    // Feature unit control selectors, A.17.7.
    const FU_MUTE_CONTROL: u8 = 0x01;
    const FU_VOLUME_CONTROL: u8 = 0x02;

    fn get(request: u8, selector: u8, channel: u8, entity: u8, interface: u8, len: u16) -> ControlRequest {
        ControlRequest {
            request_type: GET_INTERFACE,
            request,
            value: u16::from(selector) << 8 | u16::from(channel),
            index: entity_index(entity, interface),
            data: Data::In { len },
        }
    }

    fn set_cur(selector: u8, channel: u8, entity: u8, interface: u8, le: &[u8]) -> ControlRequest {
        ControlRequest {
            request_type: SET_INTERFACE,
            request: CUR,
            value: u16::from(selector) << 8 | u16::from(channel),
            index: entity_index(entity, interface),
            data: out(le),
        }
    }

    /// wLength of a RANGE answer with `subranges` subranges of `layout_bytes`-byte values
    /// (§5.2.3: wNumSubRanges, then MIN, MAX, RES per subrange). Ask with
    /// `range_len(0, _)` = 2 first to learn the count: some devices answer only a request
    /// of the exact length.
    pub fn range_len(subranges: u16, layout_bytes: u16) -> u16 {
        2u16.saturating_add(subranges.saturating_mul(3).saturating_mul(layout_bytes))
    }

    /// wNumSubRanges at the head of any RANGE answer.
    pub fn parse_range_count(answer: &[u8]) -> Result<u16, UsbAudioError> {
        let b = need(answer, 2)?;
        Ok(u16::from_le_bytes([b[0], b[1]]))
    }

    /// GET CUR of a clock source's sampling frequency (§5.2.5.1.1): layout 3, 4 bytes.
    pub fn get_sam_freq(clock: u8, interface: u8) -> ControlRequest {
        get(CUR, CS_SAM_FREQ_CONTROL, 0, clock, interface, 4)
    }

    /// SET CUR of a clock source's sampling frequency (§5.2.5.1.1).
    pub fn set_sam_freq(clock: u8, interface: u8, rate: u32) -> ControlRequest {
        set_cur(CS_SAM_FREQ_CONTROL, 0, clock, interface, &rate.to_le_bytes())
    }

    /// GET RANGE of a clock source's sampling frequency (§5.2.5.1.1), `len` = [`range_len`].
    pub fn get_sam_freq_range(clock: u8, interface: u8, len: u16) -> ControlRequest {
        get(RANGE, CS_SAM_FREQ_CONTROL, 0, clock, interface, len)
    }

    /// The 4-byte rate a GET CUR answers.
    pub fn parse_sam_freq(answer: &[u8]) -> Result<u32, UsbAudioError> {
        let b = need(answer, 4)?;
        Ok(u32::from_le_bytes([b[0], b[1], b[2], b[3]]))
    }

    /// A layout-3 RANGE answer (§5.2.3.3): wNumSubRanges, then dMIN, dMAX, dRES each.
    /// A shorter answer than announced keeps the whole subranges it has, as some devices
    /// answer a fixed-size buffer.
    pub fn parse_freq_ranges(answer: &[u8]) -> Result<Vec<FreqRange>, UsbAudioError> {
        let n = usize::from(parse_range_count(answer)?);
        let body = &answer[2..];
        if n > 0 && body.len() < 12 {
            return Err(UsbAudioError::ShortResponse { need: 14, got: answer.len() });
        }
        Ok(body
            .as_chunks::<12>()
            .0
            .iter()
            .take(n)
            .map(|c| FreqRange {
                min: u32::from_le_bytes([c[0], c[1], c[2], c[3]]),
                max: u32::from_le_bytes([c[4], c[5], c[6], c[7]]),
                res: u32::from_le_bytes([c[8], c[9], c[10], c[11]]),
            })
            .collect())
    }

    /// GET CUR of a clock source's validity (§5.2.5.1.2): 1 byte, true when the clock runs.
    pub fn get_clock_valid(clock: u8, interface: u8) -> ControlRequest {
        get(CUR, CS_CLOCK_VALID_CONTROL, 0, clock, interface, 1)
    }

    /// GET CUR of a clock selector (§5.2.5.2.1): the 1-based input pin in use.
    pub fn get_clock_selector(selector: u8, interface: u8) -> ControlRequest {
        get(CUR, CX_CLOCK_SELECTOR_CONTROL, 0, selector, interface, 1)
    }

    pub fn set_clock_selector(selector: u8, interface: u8, pin: u8) -> ControlRequest {
        set_cur(CX_CLOCK_SELECTOR_CONTROL, 0, selector, interface, &[pin])
    }

    /// GET CUR of a feature unit channel's mute (§5.2.5.7.1): layout 1.
    pub fn get_mute(unit: u8, channel: u8, interface: u8) -> ControlRequest {
        get(CUR, FU_MUTE_CONTROL, channel, unit, interface, 1)
    }

    pub fn set_mute(unit: u8, channel: u8, interface: u8, mute: bool) -> ControlRequest {
        set_cur(FU_MUTE_CONTROL, channel, unit, interface, &[u8::from(mute)])
    }

    /// GET CUR of a feature unit channel's volume (§5.2.5.7.2): layout 2, read with
    /// [`parse_i16`].
    pub fn get_volume(unit: u8, channel: u8, interface: u8) -> ControlRequest {
        get(CUR, FU_VOLUME_CONTROL, channel, unit, interface, 2)
    }

    pub fn set_volume(unit: u8, channel: u8, interface: u8, raw: i16) -> ControlRequest {
        set_cur(FU_VOLUME_CONTROL, channel, unit, interface, &raw.to_le_bytes())
    }

    /// GET RANGE of a feature unit channel's volume (§5.2.5.7.2), `len` = [`range_len`].
    pub fn get_volume_range(unit: u8, channel: u8, interface: u8, len: u16) -> ControlRequest {
        get(RANGE, FU_VOLUME_CONTROL, channel, unit, interface, len)
    }

    /// A layout-2 RANGE answer (§5.2.3.2): wNumSubRanges, then wMIN, wMAX, wRES each.
    pub fn parse_volume_ranges(answer: &[u8]) -> Result<Vec<VolumeRange>, UsbAudioError> {
        let n = usize::from(parse_range_count(answer)?);
        let body = &answer[2..];
        if n > 0 && body.len() < 6 {
            return Err(UsbAudioError::ShortResponse { need: 8, got: answer.len() });
        }
        Ok(body
            .as_chunks::<6>()
            .0
            .iter()
            .take(n)
            .map(|c| VolumeRange {
                min: i16::from_le_bytes([c[0], c[1]]),
                max: i16::from_le_bytes([c[2], c[3]]),
                res: i16::from_le_bytes([c[4], c[5]]),
            })
            .collect())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Every SETUP field, checked against values worked out by hand from the specs.
    #[test]
    fn uac2_clock_requests() {
        // Clock source 0x29 on AC interface 0: wIndex 0x2900, wValue CS_SAM_FREQ_CONTROL << 8.
        let r = uac2::set_sam_freq(0x29, 0, 96_000);
        assert_eq!((r.request_type, r.request, r.value, r.index), (0x21, 0x01, 0x0100, 0x2900));
        assert_eq!(r.out_bytes(), &[0x00, 0x77, 0x01, 0x00]); // 96000 = 0x0001_7700
        assert_eq!(r.length(), 4);

        let r = uac2::get_sam_freq(0x29, 0);
        assert_eq!((r.request_type, r.request, r.value, r.index, r.data), (0xA1, 0x01, 0x0100, 0x2900, Data::In { len: 4 }));
        assert!(r.out_bytes().is_empty());

        let r = uac2::get_sam_freq_range(0x10, 2, uac2::range_len(0, 4));
        assert_eq!((r.request_type, r.request, r.value, r.index, r.length()), (0xA1, 0x02, 0x0100, 0x1002, 2));
        assert_eq!(uac2::range_len(6, 4), 2 + 6 * 12);
        assert_eq!(uac2::range_len(u16::MAX, 4), u16::MAX);

        let r = uac2::get_clock_valid(0x29, 0);
        assert_eq!((r.request_type, r.request, r.value, r.index, r.length()), (0xA1, 0x01, 0x0200, 0x2900, 1));

        let r = uac2::get_clock_selector(0x28, 0);
        assert_eq!((r.request_type, r.request, r.value, r.index, r.length()), (0xA1, 0x01, 0x0100, 0x2800, 1));
        let r = uac2::set_clock_selector(0x28, 0, 2);
        assert_eq!((r.request_type, r.request, r.value, r.index), (0x21, 0x01, 0x0100, 0x2800));
        assert_eq!(r.out_bytes(), &[2]);
    }

    #[test]
    fn uac2_feature_requests() {
        // Volume of channel 1 on unit 0x0A: wValue = FU_VOLUME_CONTROL << 8 | 1.
        let r = uac2::set_volume(0x0A, 1, 0, db_to_volume(-6.0));
        assert_eq!((r.request_type, r.request, r.value, r.index), (0x21, 0x01, 0x0201, 0x0A00));
        assert_eq!(r.out_bytes(), &(-6 * 256i16).to_le_bytes());
        let r = uac2::get_volume_range(0x0A, 0, 0, uac2::range_len(1, 2));
        assert_eq!((r.request_type, r.request, r.value, r.index, r.length()), (0xA1, 0x02, 0x0200, 0x0A00, 8));
        let r = uac2::set_mute(0x0A, 0, 0, true);
        assert_eq!((r.request_type, r.request, r.value, r.index), (0x21, 0x01, 0x0100, 0x0A00));
        assert_eq!(r.out_bytes(), &[1]);
        let r = uac2::get_mute(0x0A, 2, 0);
        assert_eq!((r.request_type, r.value, r.length()), (0xA1, 0x0102, 1));
        let r = uac2::get_volume(0x0A, 2, 0);
        assert_eq!((r.request_type, r.request, r.value, r.length()), (0xA1, 0x01, 0x0202, 2));
    }

    #[test]
    fn uac1_requests() {
        // Endpoint 0x01: recipient endpoint, wIndex = the address, 3-byte rate.
        let r = uac1::set_sam_freq(0x01, 44_100);
        assert_eq!((r.request_type, r.request, r.value, r.index), (0x22, 0x01, 0x0100, 0x0001));
        assert_eq!(r.out_bytes(), &[0x44, 0xAC, 0x00]); // 44100 = 0x00AC44
        let r = uac1::get_sam_freq(0x01);
        assert_eq!((r.request_type, r.request, r.value, r.index, r.length()), (0xA2, 0x81, 0x0100, 0x0001, 3));
        assert_eq!(uac1::parse_sam_freq(&[0x80, 0xBB, 0x00]), Ok(48_000));

        // Unit 2 on interface 0, master channel.
        let r = uac1::get_volume(2, 0, 0, uac1::VolumeAttr::Min);
        assert_eq!((r.request_type, r.request, r.value, r.index, r.length()), (0xA1, 0x82, 0x0200, 0x0200, 2));
        assert_eq!(uac1::get_volume(2, 0, 0, uac1::VolumeAttr::Cur).request, 0x81);
        assert_eq!(uac1::get_volume(2, 0, 0, uac1::VolumeAttr::Max).request, 0x83);
        assert_eq!(uac1::get_volume(2, 0, 0, uac1::VolumeAttr::Res).request, 0x84);
        let r = uac1::set_volume(2, 1, 0, VOLUME_SILENCE);
        assert_eq!((r.request_type, r.request, r.value, r.index), (0x21, 0x01, 0x0201, 0x0200));
        assert_eq!(r.out_bytes(), &[0x00, 0x80]);
        let r = uac1::set_mute(2, 0, 0, false);
        assert_eq!((r.value, r.out_bytes()), (0x0100, &[0u8][..]));
        assert_eq!(uac1::get_mute(2, 0, 0).request, 0x81);
    }

    #[test]
    fn range_answers() {
        // Two discrete rates and a 44.1-family stepped range.
        let mut a = vec![3, 0];
        for (min, max, res) in [(44_100u32, 44_100u32, 0u32), (48_000, 48_000, 0), (88_200, 352_800, 88_200)] {
            a.extend(min.to_le_bytes());
            a.extend(max.to_le_bytes());
            a.extend(res.to_le_bytes());
        }
        let ranges = uac2::parse_freq_ranges(&a).unwrap();
        assert_eq!(ranges.len(), 3);
        assert!(ranges[2].contains(264_600) && !ranges[2].contains(300_000));
        let rates: Vec<f64> = rate_ranges(&ranges).iter().map(|r| r.min).collect();
        assert_eq!(rates, [44_100.0, 48_000.0, 88_200.0, 176_400.0, 264_600.0, 352_800.0]);
        // Announces 3, carries 2: keeps the 2.
        assert_eq!(uac2::parse_freq_ranges(&a[..2 + 24 + 5]).unwrap().len(), 2);
        assert!(uac2::parse_freq_ranges(&a[..5]).is_err());
        assert_eq!(uac2::parse_freq_ranges(&[0, 0]), Ok(Vec::new()));
        // A continuous range and a fine-stepped one stay ranges.
        let wide = [FreqRange { min: 8_000, max: 192_000, res: 0 }, FreqRange { min: 8_000, max: 192_000, res: 1 }];
        assert_eq!(rate_ranges(&wide), [RateRange { min: 8_000.0, max: 192_000.0 }; 2]);

        let v = [1, 0, 0x00, 0x81, 0x00, 0x00, 0x80, 0x00]; // −127 dB .. 0 dB in 0.5 dB steps
        assert_eq!(uac2::parse_volume_ranges(&v), Ok(vec![VolumeRange { min: -127 * 256, max: 0, res: 128 }]));
        assert!(uac2::parse_volume_ranges(&v[..4]).is_err());
    }

    #[test]
    fn volume_units() {
        assert_eq!(volume_to_db(VOLUME_SILENCE), None);
        assert_eq!(volume_to_db(0x7FFF), Some(127.99609375));
        assert_eq!(volume_to_db(-0x0180), Some(-1.5));
        assert_eq!(db_to_volume(-1.5), -0x0180);
        assert_eq!(db_to_volume(200.0), 0x7FFF);
        assert_eq!(db_to_volume(-200.0), -0x7FFF);
        assert_eq!(db_to_volume(f64::NEG_INFINITY), VOLUME_SILENCE);
        assert_eq!(parse_i16(&[0x00, 0xFA]), Ok(-0x0600));
        assert_eq!(parse_bool(&[]), Err(UsbAudioError::ShortResponse { need: 1, got: 0 }));
        assert_eq!(parse_u8(&[2]), Ok(2));
    }
}
