//! What we know of particular DACs' native DSD, in our own format.
//!
//! A row matches a DAC by vendor id, optionally product id, optionally a bcdDevice range; the
//! most specific match wins (see [`super::profile::resolve`]). Every row says where its facts
//! come from. A row only states facts about the device (ids, layout, which alt, a vendor
//! request's values and timing); it never comes from another driver's code.
//!
//! What may go in a row: our own test on the hardware, a DAC report a listener sent us, the
//! vendor's own documentation, or a fact stated in public prose (a changelog, a commit message,
//! a forum post) with its link. Only our own test makes a DAC [`super::profile::Trust::Confirmed`]
//! on its own; the rest make it "should work" until a listener confirms it.

use super::layout::DsdLayout;
use super::profile::{AltRule, ModeSwitch};

/// Where a row's facts come from.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Evidence {
    /// We played native DSD on this DAC and heard both channels clean.
    OurHardware { date: &'static str },
    /// A listener's DAC report and listening check.
    Report { reference: &'static str },
    /// The maker's own documentation.
    VendorDoc { url: &'static str },
    /// A fact stated in public prose (not code).
    PublicFact { url: &'static str },
}

/// One DAC model (or family) and how it takes native DSD.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct QuirkRow {
    pub vid: u16,
    /// None: every product of the vendor.
    pub pid: Option<u16>,
    /// bcdDevice range, inclusive. None: every release.
    pub bcd: Option<(u16, u16)>,
    pub layout: DsdLayout,
    pub alt: AltRule,
    pub mode_switch: Option<ModeSwitch>,
    /// Silence before the music when the DAC locks anew, where the default is too short.
    pub lead_in_ms: Option<u16>,
    pub evidence: Evidence,
    /// What was found, by whom or where, in words.
    pub source: &'static str,
}

impl QuirkRow {
    /// Whether the row is about this device.
    pub fn matches(&self, vid: u16, pid: u16, bcd: u16) -> bool {
        self.vid == vid && self.pid.is_none_or(|p| p == pid) && self.bcd.is_none_or(|(lo, hi)| (lo..=hi).contains(&bcd))
    }

    /// How specific the row is: a product beats a vendor, a release range beats every release.
    pub fn specificity(&self) -> (bool, bool) {
        (self.pid.is_some(), self.bcd.is_some())
    }
}

/// The table. A row is here only when a source states something about the wire (the layout,
/// or which firmware takes which): a DAC whose only known fact is that it takes native DSD on
/// a RAW_DATA alt gets the same from the heuristic. Alt numbers are not pinned: firmware
/// updates move them, and the RAW_DATA alt is the one to use. None of these rows is our own
/// test, so each DAC still needs the listening check.
///
/// A DAC with no RAW_DATA alt is never offered native DSD, so a model that only claims DSD
/// (one that broke under a vendor-wide rule elsewhere) needs no row to block it.
pub static ROWS: &[QuirkRow] = &[
    QuirkRow {
        vid: 0x2972,
        pid: Some(0x0047),
        // The firmware we tested; another release falls to the heuristic until it is heard.
        bcd: Some((0x0104, 0x0104)),
        layout: DsdLayout::U32_BE,
        alt: AltRule::Lowest,
        mode_switch: None,
        lead_in_ms: None,
        evidence: Evidence::OurHardware { date: "2026-12-07" },
        source: "Our own test on a FiiO Q7 (firmware 1.04): native DSD64, DSD128, DSD256 and DSD512 on its RAW_DATA alt, clock at DSD/32, both channels clean, the DAC showing the DSD rate.",
    },
    QuirkRow {
        vid: 0x152a,
        pid: None,
        bcd: None,
        layout: DsdLayout::U32_BE,
        alt: AltRule::Lowest,
        mode_switch: None,
        lead_in_ms: None,
        evidence: Evidence::PublicFact { url: "https://github.com/torvalds/linux/commit/1ea0358ecb84" },
        source: "Thesycon-based DACs (vendor 152a): native DSD on the RAW_DATA alt as DSD_U32_BE, up to DSD512, per the commit message adding the vendor.",
    },
    QuirkRow {
        vid: 0x16d0,
        pid: Some(0x071a),
        bcd: Some((0x0199, 0x0199)),
        layout: DsdLayout::U32_LE,
        alt: AltRule::Lowest,
        mode_switch: None,
        lead_in_ms: None,
        evidence: Evidence::PublicFact { url: "https://community.volumio.com/t/the-opposite-behavior-of-the-dsd-settings/51859/35" },
        source: "Amanero Combo384 on firmware 0x0199: DSD_U32_LE, unlike its later firmware. One forum post states it; the listening check settles it.",
    },
    QuirkRow {
        vid: 0x16d0,
        pid: Some(0x071a),
        bcd: Some((0x019b, 0x019b)),
        layout: DsdLayout::U32_BE,
        alt: AltRule::Lowest,
        mode_switch: None,
        lead_in_ms: None,
        evidence: Evidence::PublicFact { url: "https://community.volumio.com/t/the-opposite-behavior-of-the-dsd-settings/51859/35" },
        source: "Amanero Combo384 on firmware 0x019b: DSD_U32_BE (the same post; the layout changing with firmware is stated elsewhere too).",
    },
    QuirkRow {
        vid: 0x16d0,
        pid: Some(0x071a),
        bcd: Some((0x0203, 0x0203)),
        layout: DsdLayout::U32_BE,
        alt: AltRule::Lowest,
        mode_switch: None,
        lead_in_ms: None,
        evidence: Evidence::PublicFact { url: "https://community.volumio.com/t/the-opposite-behavior-of-the-dsd-settings/51859/35" },
        source: "Amanero Combo384 on firmware 0x0203: DSD_U32_BE (the same post).",
    },
    QuirkRow {
        vid: 0x16d0,
        pid: Some(0x0ab1),
        bcd: None,
        layout: DsdLayout::U32_BE,
        alt: AltRule::Lowest,
        mode_switch: None,
        lead_in_ms: None,
        evidence: Evidence::PublicFact { url: "https://github.com/torvalds/linux/commit/21a9ab5b90b3" },
        source: "PureAudio APA DAC: native DSD as DSD_U32_BE, per the commit message adding it.",
    },
    QuirkRow {
        vid: 0x16d0,
        pid: Some(0xeca1),
        bcd: None,
        layout: DsdLayout::U32_BE,
        alt: AltRule::Lowest,
        mode_switch: None,
        lead_in_ms: None,
        evidence: Evidence::PublicFact { url: "https://github.com/torvalds/linux/commit/21a9ab5b90b3" },
        source: "PureAudio DAC5: native DSD as DSD_U32_BE, per the commit message adding it.",
    },
    QuirkRow {
        vid: 0x20b1,
        pid: Some(0x2009),
        bcd: None,
        layout: DsdLayout::U32_BE,
        alt: AltRule::Lowest,
        mode_switch: None,
        lead_in_ms: None,
        evidence: Evidence::PublicFact { url: "https://github.com/lintweaker/xmos-native-dsd" },
        source: "DIYINHK USB to I2S/DSD interface: native DSD as DSD_U32_BE, per the native DSD patch set's README.",
    },
    QuirkRow {
        vid: 0x20b1,
        pid: Some(0x3008),
        bcd: None,
        layout: DsdLayout::U32_BE,
        alt: AltRule::Lowest,
        mode_switch: None,
        lead_in_ms: None,
        evidence: Evidence::PublicFact { url: "https://github.com/lintweaker/xmos-native-dsd" },
        source: "iFi micro and nano iDSD: native DSD as DSD_U32_BE (first listed as little-endian, then corrected), per the native DSD patch set's README.",
    },
    QuirkRow {
        vid: 0x32bb,
        pid: Some(0x0004),
        bcd: None,
        layout: DsdLayout::U32_BE,
        alt: AltRule::Lowest,
        mode_switch: None,
        lead_in_ms: None,
        evidence: Evidence::PublicFact { url: "https://github.com/torvalds/linux/commit/d24b03248ac6" },
        source: "HiBy FC4: DSD_U32_BE with no DoP and no bit reversal, DSD256 tested, per the commit message adding it.",
    },
    QuirkRow {
        vid: 0x0661,
        pid: Some(0x0883),
        bcd: None,
        layout: DsdLayout::U32_BE,
        alt: AltRule::Lowest,
        mode_switch: None,
        lead_in_ms: None,
        evidence: Evidence::PublicFact { url: "https://github.com/torvalds/linux/commit/fe7cd89f0e29" },
        source: "iBasso DC04U (under another company's vendor id): native DSD as DSD_U32_BE, per the commit message adding it.",
    },
];

#[cfg(test)]
mod tests {
    use super::*;

    fn overlap(a: Option<(u16, u16)>, b: Option<(u16, u16)>) -> bool {
        match (a, b) {
            (Some((a0, a1)), Some((b0, b1))) => a0 <= b1 && b0 <= a1,
            _ => true,
        }
    }

    /// No two rows of the same specificity can match one device: which wins must never depend
    /// on the order of the table.
    #[test]
    fn rows_never_tie() {
        for (i, a) in ROWS.iter().enumerate() {
            for b in &ROWS[i + 1..] {
                let same_device = a.vid == b.vid && (a.pid.is_none() || b.pid.is_none() || a.pid == b.pid);
                let tie = same_device && a.specificity() == b.specificity() && a.pid == b.pid && overlap(a.bcd, b.bcd);
                assert!(!tie, "rows tie: {a:?} / {b:?}");
            }
        }
    }

    /// Every row says where its facts come from, and links them when they are not ours.
    #[test]
    fn every_row_cites_its_source() {
        for r in ROWS {
            assert!(r.source.len() >= 20, "{r:?}");
            match r.evidence {
                Evidence::OurHardware { date } => assert!(date.len() == 10 && date.starts_with("20"), "{r:?}"),
                Evidence::Report { reference } => assert!(!reference.is_empty(), "{r:?}"),
                Evidence::VendorDoc { url } | Evidence::PublicFact { url } => assert!(url.starts_with("https://"), "{r:?}"),
            }
            if let Some((lo, hi)) = r.bcd {
                assert!(lo <= hi, "{r:?}");
            }
            if let Some(m) = r.mode_switch {
                assert!(m.settle_ms > 0, "a mode switch needs time to settle: {r:?}");
            }
        }
    }

    #[test]
    fn matching_and_specificity() {
        let row = |pid, bcd| QuirkRow { pid, bcd, ..ROWS[0] };
        assert!(row(None, None).matches(0x2972, 0x1234, 0x0100));
        assert!(!row(Some(0x0047), None).matches(0x2972, 0x1234, 0x0100));
        assert!(row(Some(0x0047), Some((0x0100, 0x0199))).matches(0x2972, 0x0047, 0x0199));
        assert!(!row(Some(0x0047), Some((0x0100, 0x0199))).matches(0x2972, 0x0047, 0x0200));
        assert!(row(Some(1), Some((0, 1))).specificity() > row(Some(1), None).specificity());
        assert!(row(Some(1), None).specificity() > row(None, Some((0, 1))).specificity());
    }
}
