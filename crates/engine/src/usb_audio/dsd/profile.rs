//! What the driver may do with one DAC's native DSD, and how sure we are of it.
//!
//! [`resolve`] looks at, most trusted first: a layout set for this model by hand (a support
//! answer to a DAC report), the quirk table's most specific row, then the shape of the DAC's
//! RAW_DATA alt. Then a listener's one-time check, if they did it for that same layout on
//! that same alt setting, confirms it or rules it out.

use serde::{Deserialize, Serialize};

use super::layout::DsdLayout;
use super::quirks::{Evidence, QuirkRow, ROWS};
use crate::usb_audio::pack::playable;
use crate::usb_audio::requests::{ControlRequest, Data};
use crate::usb_audio::{FormatKind, StreamAlt};

/// Silence sent ahead of the music when the DAC locks to a new rate or format, unless a row
/// says otherwise (the PCM and DoP lead-in is the same).
pub const LEAD_IN_MS: u16 = 300;
/// Silence sent after the music before a native stream stops, so the DAC never sees the
/// stream cut off mid-signal.
pub const LEAD_OUT_MS: u16 = 60;

/// Which RAW_DATA alt carries native DSD, of those with the layout's subslot.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum AltRule {
    Lowest,
    Highest,
    /// This alt setting number.
    Number(u8),
}

impl AltRule {
    /// The alt among `alts` (all of them candidates), by (interface, alt setting).
    pub fn pick<'a>(self, alts: impl Iterator<Item = &'a StreamAlt>) -> Option<&'a StreamAlt> {
        let key = |a: &&StreamAlt| (a.interface, a.alt_setting);
        match self {
            Self::Lowest => alts.min_by_key(key),
            Self::Highest => alts.max_by_key(key),
            Self::Number(n) => alts.filter(|a| a.alt_setting == n).min_by_key(key),
        }
    }
}

/// Which interface a vendor request names in wIndex.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum SwitchIndex {
    ControlInterface,
    StreamingInterface,
}

/// A vendor-specific request some DACs need to switch between PCM and native DSD, accepted
/// while the streaming interface is on alt 0, after which the DAC needs `settle_ms`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct ModeSwitch {
    pub request_type: u8,
    pub request: u8,
    pub index: SwitchIndex,
    pub value_dsd: u16,
    pub value_pcm: u16,
    pub settle_ms: u16,
}

impl ModeSwitch {
    /// The request switching the DAC to native DSD (`dsd`) or back to PCM.
    pub fn request(&self, dsd: bool, control_interface: u8, streaming_interface: u8) -> ControlRequest {
        let interface = match self.index {
            SwitchIndex::ControlInterface => control_interface,
            SwitchIndex::StreamingInterface => streaming_interface,
        };
        ControlRequest {
            request_type: self.request_type,
            request: self.request,
            value: if dsd { self.value_dsd } else { self.value_pcm },
            index: u16::from(interface),
            data: Data::Out { bytes: [0; 4], len: 0 },
        }
    }
}

/// How sure we are that native DSD reaches this DAC bit for bit.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
pub enum Trust {
    /// Not offered: no layout we can send safely.
    NotOffered,
    /// The usual layout, or a reported one: not confirmed on this DAC yet.
    ShouldWork,
    /// We heard it clean on this DAC, or the listener did: bit-perfect.
    Confirmed,
}

/// What the listener answered to the one-time check.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum Answer {
    Clean,
    Noise,
    OneSide,
    Silent,
}

/// The check's answer, with what it was asked about: it counts only for that layout on that
/// alt setting (the alt itself, not the rule that picked it).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct Heard {
    pub answer: Answer,
    pub layout: DsdLayout,
    pub interface: u8,
    pub alt_setting: u8,
}

/// A layout set for a model by hand, over the table and the heuristic.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct LayoutOverride {
    pub layout: DsdLayout,
    pub alt: AltRule,
}

/// Where the layout came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Basis {
    Override,
    Table(&'static QuirkRow),
    /// A stereo RAW_DATA alt of 32 bits in 4 bytes: the XMOS/Thesycon convention, DSD_U32_BE.
    Heuristic,
}

/// Everything the driver needs to play native DSD on a DAC.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DsdProfile {
    pub layout: DsdLayout,
    pub alt: AltRule,
    /// The alt setting `alt` picks on this DAC.
    pub interface: u8,
    pub alt_setting: u8,
    pub mode_switch: Option<ModeSwitch>,
    pub lead_in_ms: u16,
    pub lead_out_ms: u16,
    pub basis: Basis,
}

/// A native DSD stream to start: the rate, and the DAC's profile (layout, alt, vendor switch,
/// timing).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct NativeSpec {
    pub dsd: super::rates::DsdRate,
    pub profile: DsdProfile,
}

impl NativeSpec {
    /// The wire's frame rate: what the raw alt's clock runs at.
    pub fn frame_rate(&self) -> u32 {
        self.profile.layout.frame_rate(self.dsd)
    }
}

/// Why the resolution came out as it did, for the report and the settings' wording.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Why {
    /// A table row with our own test, or the listener's Clean answer.
    Confirmed,
    /// The table's row, not our own test.
    Row,
    Heuristic,
    Override,
    /// No RAW_DATA alt at all.
    NoRawAlt,
    /// RAW_DATA alts, but all need implicit feedback, which this driver doesn't run.
    ImplicitFeedbackOnly,
    /// RAW_DATA alts of a shape no layout we know of fits, and no row about them.
    UnknownShape,
    /// The layout from the table or an override has no alt of its width.
    LayoutDoesNotFit,
    /// The listener heard this layout and it wasn't clean.
    ListenerHeard(Answer),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Resolution {
    /// None unless native DSD is offered.
    pub profile: Option<DsdProfile>,
    /// What the listener heard and turned down, for the report only: never played.
    pub tried: Option<DsdProfile>,
    pub trust: Trust,
    pub why: Why,
}

impl Resolution {
    fn not_offered(why: Why) -> Self {
        Self { profile: None, tried: None, trust: Trust::NotOffered, why }
    }
}

/// The stereo RAW_DATA alts with `layout`'s subslot that this driver can play.
pub(crate) fn raw_alts(alts: &[StreamAlt], layout: DsdLayout) -> impl Iterator<Item = &StreamAlt> {
    alts.iter().filter(move |a| {
        a.format == FormatKind::RawData && a.channels == 2 && usize::from(a.subslot_bytes) == layout.subslot_bytes() && playable(a)
    })
}

/// The heuristic's alt: the lowest stereo raw alt of 32 bits in 4 bytes. (A 24-in-32 raw
/// alt has the same subslot and isn't the shape it vouches for.)
fn heuristic_alt(alts: &[StreamAlt]) -> Option<&StreamAlt> {
    raw_alts(alts, DsdLayout::U32_BE).filter(|a| a.bit_resolution == 32).min_by_key(|a| (a.interface, a.alt_setting))
}

/// The most specific row about this device, if any.
pub fn row_for(vid: u16, pid: u16, bcd: u16) -> Option<&'static QuirkRow> {
    ROWS.iter().filter(|r| r.matches(vid, pid, bcd)).max_by_key(|r| r.specificity())
}

/// What native DSD this DAC gets: the profile, how sure we are, and why.
pub fn resolve(
    vid: u16,
    pid: u16,
    bcd: u16,
    alts: &[StreamAlt],
    over: Option<LayoutOverride>,
    heard: Option<Heard>,
) -> Resolution {
    resolve_with(row_for(vid, pid, bcd), alts, over, heard)
}

/// [`resolve`] with the device's row already looked up.
fn resolve_with(row: Option<&'static QuirkRow>, alts: &[StreamAlt], over: Option<LayoutOverride>, heard: Option<Heard>) -> Resolution {
    let raw: Vec<&StreamAlt> = alts.iter().filter(|a| a.format == FormatKind::RawData).collect();
    if raw.is_empty() {
        return Resolution::not_offered(Why::NoRawAlt);
    }
    if !raw.iter().any(|a| playable(a)) {
        return Resolution::not_offered(Why::ImplicitFeedbackOnly);
    }
    let by_rule = |layout, rule: AltRule| rule.pick(raw_alts(alts, layout));
    let (layout, alt, chosen, basis, why) = if let Some(o) = over {
        (o.layout, o.alt, by_rule(o.layout, o.alt), Basis::Override, Why::Override)
    } else if let Some(r) = row {
        (r.layout, r.alt, by_rule(r.layout, r.alt), Basis::Table(r), Why::Row)
    } else if let Some(a) = heuristic_alt(alts) {
        // The rule is for the report; the alt is the one the shape was checked on.
        let rule = if by_rule(DsdLayout::U32_BE, AltRule::Lowest).is_some_and(|l| std::ptr::eq(l, a)) { AltRule::Lowest } else { AltRule::Number(a.alt_setting) };
        (DsdLayout::U32_BE, rule, Some(a), Basis::Heuristic, Why::Heuristic)
    } else {
        return Resolution::not_offered(Why::UnknownShape);
    };
    let Some(chosen) = chosen else {
        return Resolution::not_offered(Why::LayoutDoesNotFit);
    };
    // A vendor switch or a longer lock is about the device, whoever says its layout.
    let profile = DsdProfile {
        layout,
        alt,
        interface: chosen.interface,
        alt_setting: chosen.alt_setting,
        mode_switch: row.and_then(|r| r.mode_switch),
        lead_in_ms: row.and_then(|r| r.lead_in_ms).unwrap_or(LEAD_IN_MS),
        lead_out_ms: LEAD_OUT_MS,
        basis,
    };
    let same_wire = |l: DsdLayout, a: &StreamAlt| l.wire_eq(layout) && std::ptr::eq(a, chosen);
    let heard = heard.filter(|h| h.layout.wire_eq(layout) && (h.interface, h.alt_setting) == (chosen.interface, chosen.alt_setting));
    // Our own test vouches for the wire it played, by whatever rule that wire is reached.
    let ours = row.is_some_and(|r| {
        matches!(r.evidence, Evidence::OurHardware { .. }) && by_rule(r.layout, r.alt).is_some_and(|a| same_wire(r.layout, a))
    });
    match heard.map(|h| h.answer) {
        Some(Answer::Clean) => Resolution { profile: Some(profile), tried: None, trust: Trust::Confirmed, why: Why::Confirmed },
        Some(a) => Resolution { tried: Some(profile), ..Resolution::not_offered(Why::ListenerHeard(a)) },
        None if ours => Resolution { profile: Some(profile), tried: None, trust: Trust::Confirmed, why: Why::Confirmed },
        None => Resolution { profile: Some(profile), tried: None, trust: Trust::ShouldWork, why },
    }
}

#[cfg(test)]
mod tests {
    use super::super::super::{fixtures, parse};
    use super::*;

    fn q7_alts() -> Vec<StreamAlt> {
        parse(&fixtures::q7_real()).unwrap().functions[0].streams.clone()
    }

    /// The Q7: our own row, so confirmed without a check, on its RAW_DATA alt.
    #[test]
    fn q7_is_confirmed_by_our_row() {
        let alts = q7_alts();
        let r = resolve(0x2972, 0x0047, 0x0104, &alts, None, None);
        assert_eq!((r.trust, r.why), (Trust::Confirmed, Why::Confirmed));
        let p = r.profile.unwrap();
        assert_eq!((p.layout, p.alt, p.mode_switch, p.lead_in_ms, p.lead_out_ms), (DsdLayout::U32_BE, AltRule::Lowest, None, 300, 60));
        assert_eq!((p.interface, p.alt_setting), (1, 3));
        // Our test was on this firmware only: another release is the heuristic's, to be heard.
        let r = resolve(0x2972, 0x0047, 0x0105, &alts, None, None);
        assert_eq!((r.trust, r.why), (Trust::ShouldWork, Why::Heuristic));
        assert!(matches!(p.basis, Basis::Table(_)));
        let alt = p.alt.pick(raw_alts(&alts, p.layout)).unwrap();
        assert_eq!(alt.format, FormatKind::RawData);
    }

    /// Another DAC with the same shape: the usual layout, to be confirmed by ear. The answer
    /// counts only for the layout and alt it was given for.
    #[test]
    fn same_shape_elsewhere_should_work_until_heard() {
        let alts = q7_alts();
        let r = resolve(0x1234, 0x5678, 0x0100, &alts, None, None);
        assert_eq!((r.trust, r.why), (Trust::ShouldWork, Why::Heuristic));
        let raw = alts.iter().find(|a| a.format == FormatKind::RawData).unwrap();
        let clean = Heard { answer: Answer::Clean, layout: DsdLayout::U32_BE, interface: raw.interface, alt_setting: raw.alt_setting };
        assert_eq!(resolve(0x1234, 0x5678, 0x0100, &alts, None, Some(clean)).trust, Trust::Confirmed);
        let noise = Heard { answer: Answer::Noise, ..clean };
        let r = resolve(0x1234, 0x5678, 0x0100, &alts, None, Some(noise));
        assert_eq!((r.trust, r.why, r.profile), (Trust::NotOffered, Why::ListenerHeard(Answer::Noise), None));
        // A clean answer for another layout doesn't confirm this one.
        let other = Heard { layout: DsdLayout::U32_LE, ..clean };
        assert_eq!(resolve(0x1234, 0x5678, 0x0100, &alts, None, Some(other)).trust, Trust::ShouldWork);
        // An override is a new layout to hear, even after a bad answer for the old one.
        let over = LayoutOverride { layout: DsdLayout::U32_LE, alt: AltRule::Lowest };
        let r = resolve(0x1234, 0x5678, 0x0100, &alts, Some(over), Some(noise));
        assert_eq!((r.trust, r.why, r.profile.map(|p| p.layout)), (Trust::ShouldWork, Why::Override, Some(DsdLayout::U32_LE)));
        assert_eq!(resolve(0x1234, 0x5678, 0x0100, &alts, Some(over), Some(other)).trust, Trust::Confirmed);
        // The answer is about the alt, not the rule: the same alt by its number keeps it,
        // and it says nothing of another alt.
        let by_number = LayoutOverride { layout: DsdLayout::U32_LE, alt: AltRule::Number(raw.alt_setting) };
        assert_eq!(resolve(0x1234, 0x5678, 0x0100, &alts, Some(by_number), Some(other)).trust, Trust::Confirmed);
        let elsewhere = Heard { alt_setting: raw.alt_setting + 1, ..clean };
        assert_eq!(resolve(0x1234, 0x5678, 0x0100, &alts, None, Some(elsewhere)).trust, Trust::ShouldWork);
        // Even our own row gives way to the listener's ears.
        let r = resolve(0x2972, 0x0047, 0x0104, &alts, None, Some(Heard { answer: Answer::OneSide, ..clean }));
        assert_eq!(r.trust, Trust::NotOffered);
    }

    /// A public fact gives the layout but not the trust: the listener still checks it.
    #[test]
    fn table_rows_give_the_layout_not_the_trust() {
        let alts = q7_alts();
        let r = resolve(0x16d0, 0x071a, 0x0199, &alts, None, None);
        assert_eq!((r.trust, r.why, r.profile.map(|p| p.layout)), (Trust::ShouldWork, Why::Row, Some(DsdLayout::U32_LE)));
        let r = resolve(0x16d0, 0x071a, 0x0203, &alts, None, None);
        assert_eq!((r.trust, r.why, r.profile.map(|p| p.layout)), (Trust::ShouldWork, Why::Row, Some(DsdLayout::U32_BE)));
        // A firmware no source speaks of is the heuristic's.
        assert_eq!(resolve(0x16d0, 0x071a, 0x019a, &alts, None, None).why, Why::Heuristic);
        // A vendor row covers its every product.
        assert_eq!(resolve(0x152a, 0x85dd, 0x0100, &alts, None, None).why, Why::Row);
        for r in ROWS.iter().filter(|r| !matches!(r.evidence, Evidence::OurHardware { .. })) {
            let res = resolve(r.vid, r.pid.unwrap_or(1), r.bcd.map_or(0, |b| b.0), &alts, None, None);
            assert_eq!(res.trust, Trust::ShouldWork, "{r:?}");
        }
    }

    #[test]
    fn what_is_not_offered() {
        let mut alts = q7_alts();
        // A RAW_DATA alt of 16 bits in 2 bytes, no row: no layout we'd send blind.
        for a in alts.iter_mut().filter(|a| a.format == FormatKind::RawData) {
            a.subslot_bytes = 2;
            a.bit_resolution = 16;
        }
        assert_eq!(resolve(0x1234, 1, 0, &alts, None, None).why, Why::UnknownShape);
        // An override of a width the DAC has no alt for.
        let over = LayoutOverride { layout: DsdLayout::U32_BE, alt: AltRule::Lowest };
        assert_eq!(resolve(0x1234, 1, 0, &alts, Some(over), None).why, Why::LayoutDoesNotFit);
        let over = LayoutOverride { layout: DsdLayout::U16_LE, alt: AltRule::Lowest };
        assert_eq!(resolve(0x1234, 1, 0, &alts, Some(over), None).trust, Trust::ShouldWork);
        // An alt number that doesn't exist.
        let over = LayoutOverride { layout: DsdLayout::U16_LE, alt: AltRule::Number(9) };
        assert_eq!(resolve(0x1234, 1, 0, &alts, Some(over), None).why, Why::LayoutDoesNotFit);
        // Only implicit feedback.
        let mut alts = q7_alts();
        alts.iter_mut().for_each(|a| a.feedback = None);
        assert_eq!(resolve(0x1234, 1, 0, &alts, None, None).why, Why::ImplicitFeedbackOnly);
        // No RAW_DATA alt.
        let alts = parse(&fixtures::uac1_async_24bit()).unwrap().functions[0].streams.clone();
        assert_eq!(resolve(0x1234, 1, 0, &alts, None, None), Resolution::not_offered(Why::NoRawAlt));
    }

    /// The heuristic vouches for the alt it plays, not for any alt of the DAC.
    #[test]
    fn heuristic_checks_the_alt_it_picks() {
        let mut alts = q7_alts();
        let raw = alts.iter().position(|a| a.format == FormatKind::RawData).unwrap();
        let mut wide = alts[raw].clone();
        wide.alt_setting += 1;
        alts[raw].bit_resolution = 24;
        alts.push(wide.clone());
        let r = resolve(0x1234, 1, 0, &alts, None, None);
        let p = r.profile.unwrap();
        assert_eq!((r.why, p.alt, p.alt_setting), (Why::Heuristic, AltRule::Number(wide.alt_setting), wide.alt_setting));
        // The 32-bit alt on another interface, by the same number: that one, by interface.
        let last = alts.len() - 1;
        alts[last].interface += 1;
        alts[last].alt_setting = alts[raw].alt_setting;
        let p = resolve(0x1234, 1, 0, &alts, None, None).profile.unwrap();
        assert_eq!((p.interface, p.alt_setting), (alts[raw].interface + 1, alts[raw].alt_setting));
        // 24 in 32 alone: not the shape.
        alts.pop();
        assert_eq!(resolve(0x1234, 1, 0, &alts, None, None).why, Why::UnknownShape);
    }

    /// A turned-down layout isn't played, and the report still says what it was and why it
    /// was tried. An answer counts for the wire it heard, however that wire is spelled.
    #[test]
    fn answers_go_by_the_wire() {
        let mut alts = q7_alts();
        let raw = alts.iter().position(|a| a.format == FormatKind::RawData).unwrap();
        let (interface, alt_setting) = (alts[raw].interface, alts[raw].alt_setting);
        let noise = Heard { answer: Answer::Noise, layout: DsdLayout::U32_BE, interface, alt_setting };
        let r = resolve(0x2972, 0x0047, 0x0104, &alts, None, Some(noise));
        assert_eq!((r.profile, r.trust), (None, Trust::NotOffered));
        assert!(matches!(r.tried.map(|p| (p.layout, p.basis)), Some((DsdLayout::U32_BE, Basis::Table(_)))));

        // Our row's own wire, set by hand by its number: still our test's.
        let same = LayoutOverride { layout: DsdLayout::U32_BE, alt: AltRule::Number(alt_setting) };
        assert_eq!(resolve(0x2972, 0x0047, 0x0104, &alts, Some(same), None).trust, Trust::Confirmed);
        let other = LayoutOverride { layout: DsdLayout::U32_LE, ..same };
        assert_eq!(resolve(0x2972, 0x0047, 0x0104, &alts, Some(other), None).trust, Trust::ShouldWork);

        // One-byte words: the byte order isn't on the wire, so a "new" one isn't new.
        alts[raw].subslot_bytes = 1;
        alts[raw].bit_resolution = 8;
        let u8_last = DsdLayout { bytes: super::super::layout::ByteOrder::OldestLast, ..DsdLayout::U8 };
        let over = LayoutOverride { layout: u8_last, alt: AltRule::Lowest };
        let heard = Heard { layout: DsdLayout::U8, ..noise };
        assert_eq!(resolve(0x1234, 1, 0, &alts, Some(over), Some(heard)).why, Why::ListenerHeard(Answer::Noise));
    }

    /// A row's vendor switch and lock time stay when its layout is overridden.
    #[test]
    fn an_override_keeps_the_device_setup() {
        use super::super::quirks::QuirkRow;
        let m = ModeSwitch { request_type: 0x41, request: 0x7A, index: SwitchIndex::StreamingInterface, value_dsd: 1, value_pcm: 0, settle_ms: 20 };
        static ROW: std::sync::OnceLock<QuirkRow> = std::sync::OnceLock::new();
        let row = ROW.get_or_init(|| QuirkRow { mode_switch: Some(m), lead_in_ms: Some(800), ..super::super::quirks::ROWS[0] });
        let alts = q7_alts();
        let over = LayoutOverride { layout: DsdLayout::U32_LE, alt: AltRule::Lowest };
        let p = resolve_with(Some(row), &alts, Some(over), None).profile.unwrap();
        assert_eq!((p.layout, p.mode_switch, p.lead_in_ms), (DsdLayout::U32_LE, Some(m), 800));
        assert!(matches!(p.basis, Basis::Override));
    }

    #[test]
    fn alt_rules() {
        let mut alts = q7_alts();
        let raw = alts.iter().find(|a| a.format == FormatKind::RawData).unwrap().clone();
        let mut second = raw.clone();
        second.alt_setting = raw.alt_setting + 1;
        alts.push(second);
        let pick = |rule: AltRule| rule.pick(raw_alts(&alts, DsdLayout::U32_BE)).map(|a| a.alt_setting);
        assert_eq!(pick(AltRule::Lowest), Some(raw.alt_setting));
        assert_eq!(pick(AltRule::Highest), Some(raw.alt_setting + 1));
        assert_eq!(pick(AltRule::Number(raw.alt_setting + 1)), Some(raw.alt_setting + 1));
        assert_eq!(pick(AltRule::Number(0)), None);
    }

    #[test]
    fn mode_switch_requests() {
        let m = ModeSwitch { request_type: 0x41, request: 0x7A, index: SwitchIndex::StreamingInterface, value_dsd: 1, value_pcm: 0, settle_ms: 20 };
        let r = m.request(true, 0, 1);
        assert_eq!((r.request_type, r.request, r.value, r.index, r.length()), (0x41, 0x7A, 1, 1, 0));
        let r = ModeSwitch { index: SwitchIndex::ControlInterface, ..m }.request(false, 0, 1);
        assert_eq!((r.value, r.index), (0, 0));
    }
}
