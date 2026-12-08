//! The DAC report: what our driver knows of a DAC, as plain text a listener copies and sends
//! us, so a DAC we have never seen can become a row of the table.
//!
//! Nothing here is sent anywhere: the app puts the text on the clipboard when asked.

use std::fmt::Write as _;

use super::layout::DsdLayout;
use super::profile::{Answer, Basis, Heard, Resolution, Trust, Why};
use super::rates::DsdRate;
use crate::usb_audio::{AltRates, AudioFunction, ClockNode, FormatKind, StreamAlt, UsbSpeed};

/// A raw alt's native DSD rates, as asked of its own clock at open time.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct RawRates {
    pub interface: u8,
    pub alt_setting: u8,
    /// The rates its clock lists and its packets carry.
    pub rates: Vec<DsdRate>,
    /// Listed by the clock but too big for the alt's packets (a high-bandwidth endpoint
    /// missing, typically for DSD1024).
    pub too_big: Vec<DsdRate>,
    /// What the clock answered to GET RANGE, as "min–max/res" entries; empty if it didn't.
    pub clock_ranges: Vec<String>,
}

/// What the report says, gathered as the driver opens the DAC and plays on it.
#[derive(Debug, Clone, Default)]
pub struct DacReport {
    /// App version, Android version and phone model, as one line.
    pub app: String,
    pub name: String,
    pub vid: u16,
    pub pid: u16,
    /// From the descriptors once parsed; Android's version string until then.
    pub bcd: Option<u16>,
    pub version: String,
    pub maker: String,
    pub product: String,
    pub model_key: String,
    pub speed: Option<UsbSpeed>,
    /// "UAC 2.0" and the like; None when the descriptors couldn't be read as audio.
    pub uac: Option<String>,
    /// Why our driver couldn't take the DAC, if it couldn't.
    pub setup_failed: Option<String>,
    pub pcm_rates: Option<String>,
    pub dop: Vec<DsdRate>,
    /// One line per alt setting, from [`alt_line`].
    pub alts: Vec<String>,
    /// One line per stream's clock, from [`clock_line`].
    pub clocks: Vec<String>,
    pub raw: Vec<RawRates>,
    pub native: Option<NativeLines>,
    /// Native rates the DAC refused when set (remembered for the model).
    pub refused: Vec<DsdRate>,
    /// The mode the listener chose for this DAC: "PCM", "DoP" or "Native".
    pub mode: Option<String>,
    /// The last stream started, as one line; kept until another starts or the DAC is unplugged.
    pub last_stream: Option<String>,
    pub descriptors: Vec<u8>,
}

/// The native DSD part, from [`Resolution`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NativeLines {
    pub trust: String,
    pub basis: String,
    pub layout: Option<String>,
    pub alt: Option<String>,
    pub why: String,
    pub heard: Option<String>,
}

impl NativeLines {
    /// The listener answered the check: what they heard, and what it makes of the trust.
    pub fn hear(&mut self, heard: Heard) {
        self.heard = Some(heard_line(heard));
        self.trust = format!("{:?}", if heard.answer == Answer::Clean { Trust::Confirmed } else { Trust::NotOffered });
        self.why = format!("{:?}", if heard.answer == Answer::Clean { Why::Confirmed } else { Why::ListenerHeard(heard.answer) });
    }

    pub fn new(r: &Resolution, heard: Option<Heard>) -> Self {
        // A layout the listener turned down is still shown, with where it came from.
        let shown = r.profile.or(r.tried);
        let basis = match shown.map(|p| p.basis) {
            Some(Basis::Table(row)) => format!("table row ({})", row.source),
            Some(Basis::Heuristic) => "the usual layout for a 32-bit raw stream".into(),
            Some(Basis::Override) => "set for this model by hand".into(),
            None => "none".into(),
        };
        Self {
            trust: format!("{:?}", r.trust),
            basis,
            layout: shown.map(|p| p.layout.name()),
            alt: shown.map(|p| format!("{:?} (interface {} alt {})", p.alt, p.interface, p.alt_setting)),
            why: format!("{:?}", r.why),
            heard: heard.map(heard_line),
        }
    }
}

/// One alt setting as a report line.
fn heard_line(h: Heard) -> String {
    format!("{:?} for {} on interface {} alt {}", h.answer, h.layout.name(), h.interface, h.alt_setting)
}

pub fn alt_line(a: &StreamAlt) -> String {
    let format = match a.format {
        FormatKind::Pcm => "PCM",
        FormatKind::RawData => "RAW_DATA",
        FormatKind::Other => "other",
    };
    let rates = match &a.rates {
        AltRates::FromClock => "rates from clock".to_string(),
        AltRates::Discrete(r) => format!("rates {r:?}"),
        AltRates::Continuous { min, max } => format!("rates {min}–{max}"),
    };
    let feedback = a.feedback.map_or("no feedback".to_string(), |f| format!("feedback EP {:#04x} ({} B, interval {})", f.address, f.max_packet_bytes, f.interval));
    format!(
        "interface {} alt {}: {format}, {} ch, {} bits in {} bytes, {rates}, EP {:#04x} {:?} {} B/interval (interval {}), {feedback}, clock {}",
        a.interface,
        a.alt_setting,
        a.channels,
        a.bit_resolution,
        a.subslot_bytes,
        a.endpoint.address,
        a.endpoint.sync,
        a.endpoint.max_packet_bytes,
        a.endpoint.interval,
        a.clock.as_ref().map_or("none".to_string(), clock_line),
    )
}

/// A clock tree in one line: `source 41 (programmable)`, `selector 40 [source 41, source 42]`.
pub fn clock_line(node: &ClockNode) -> String {
    match node {
        ClockNode::Source(s) => format!("source {} ({:?}, frequency {:?}, validity {:?})", s.id, s.kind, s.frequency, s.validity),
        ClockNode::Selector { id, control, inputs } => {
            format!("selector {id} ({control:?}) [{}]", inputs.iter().map(clock_line).collect::<Vec<_>>().join(", "))
        }
        ClockNode::Multiplier { id, input } => format!("multiplier {id} <- {}", clock_line(input)),
        ClockNode::Missing(id) => format!("missing {id}"),
    }
}

/// The alt and clock lines of an audio function.
pub fn function_lines(f: &AudioFunction) -> (Vec<String>, Vec<String>) {
    let alts = f.streams.iter().map(alt_line).collect();
    let mut clocks: Vec<String> = Vec::new();
    for c in f.streams.iter().filter_map(|a| a.clock.as_ref()).map(clock_line) {
        if !clocks.contains(&c) {
            clocks.push(c);
        }
    }
    (alts, clocks)
}

fn rates(v: &[DsdRate]) -> String {
    if v.is_empty() { "none".into() } else { v.iter().map(|r| r.to_string()).collect::<Vec<_>>().join(", ") }
}

impl DacReport {
    /// The report as text.
    pub fn text(&self) -> String {
        let mut t = String::new();
        let _ = writeln!(t, "DAC report");
        let _ = writeln!(t, "App: {}", self.app);
        let bcd = self.bcd.map_or(String::new(), |b| format!(", bcdDevice {b:04x}"));
        let _ = writeln!(t, "DAC: {} ({:04x}:{:04x}{bcd}, version {}, {} / {}, model {})", self.name, self.vid, self.pid, self.version, self.maker, self.product, self.model_key);
        if let Some(uac) = &self.uac {
            let _ = writeln!(t, "Class: {uac}, {}", self.speed.map_or("unknown speed".to_string(), |s| format!("{s:?} speed")));
        }
        if let Some(why) = &self.setup_failed {
            let _ = writeln!(t, "Setup failed: {why}");
        }
        if let Some(r) = &self.pcm_rates {
            let _ = writeln!(t, "PCM rates: {r}");
        }
        let _ = writeln!(t, "DoP: {}", rates(&self.dop));
        let _ = writeln!(t, "Mode chosen: {}", self.mode.as_deref().unwrap_or("not set"));
        if let Some(n) = &self.native {
            // The reason only where it adds to the trust ("Confirmed (Confirmed)" says nothing more).
            let why = if n.why == n.trust { String::new() } else { format!(" ({})", n.why) };
            let _ = writeln!(t, "Native DSD: {}{why}, {}", n.trust, n.basis);
            if let (Some(l), Some(a)) = (&n.layout, &n.alt) {
                let _ = writeln!(t, "  layout {l}, alt rule {a}");
            }
            if let Some(h) = &n.heard {
                let _ = writeln!(t, "  listening check: {h}");
            }
        }
        for r in &self.raw {
            let ranges = if r.clock_ranges.is_empty() { "no answer".to_string() } else { r.clock_ranges.join(", ") };
            let _ = writeln!(t, "  raw alt {} of interface {}: {} (too big for its packets: {}); its clock says {ranges}", r.alt_setting, r.interface, rates(&r.rates), rates(&r.too_big));
        }
        if !self.refused.is_empty() {
            let _ = writeln!(t, "  refused when set: {}", rates(&self.refused));
        }
        let _ = writeln!(t, "Last stream: {}", self.last_stream.as_deref().unwrap_or("none yet"));
        for c in &self.clocks {
            let _ = writeln!(t, "Clock: {c}");
        }
        for a in &self.alts {
            let _ = writeln!(t, "Alt: {a}");
        }
        let hex: String = self.descriptors.iter().map(|b| format!("{b:02x}")).collect();
        let _ = writeln!(t, "Descriptors: {hex}");
        t
    }
}

/// The physical wire of a native stream, for the report and the signal card: "705.6 kHz × 32
/// bit (DSD_U32_BE)".
pub fn wire_line(layout: DsdLayout, dsd: DsdRate) -> String {
    format!("{} kHz × {} bit ({})", f64::from(layout.frame_rate(dsd)) / 1000.0, 8 * layout.subslot_bytes(), layout.name())
}

#[cfg(test)]
mod tests {
    use super::super::profile::resolve;
    use super::super::super::{fixtures, parse};
    use super::*;

    #[test]
    fn a_report_says_everything_once() {
        let dev = parse(&fixtures::q7_real()).unwrap();
        let f = &dev.functions[0];
        let (alts, clocks) = function_lines(f);
        let r = resolve(dev.vendor_id, dev.product_id, dev.bcd_device, &f.streams, None, None);
        let report = DacReport {
            app: "BitSpring 0.29.0, Android 15, Phone".into(),
            name: "FiiO Q7".into(),
            vid: dev.vendor_id,
            pid: dev.product_id,
            bcd: Some(dev.bcd_device),
            version: "1.04".into(),
            maker: "FiiO".into(),
            product: "FiiO Q7".into(),
            model_key: "2972:0047:1.04".into(),
            speed: Some(UsbSpeed::High),
            uac: Some("UAC 2.0".into()),
            pcm_rates: Some("44.1–768 kHz".into()),
            dop: vec![DsdRate::DSD64, DsdRate::DSD128, DsdRate::DSD256],
            alts,
            clocks,
            raw: vec![RawRates { interface: 1, alt_setting: 3, rates: vec![DsdRate::DSD64, DsdRate::DSD512], too_big: vec![DsdRate::DSD1024], clock_ranges: vec!["44100–768000/0".into()] }],
            native: Some(NativeLines::new(&r, None)),
            mode: Some("Native".into()),
            last_stream: Some("705.6 kHz × 32 bit (DSD_U32_BE), DSD512".into()),
            descriptors: fixtures::q7_real(),
            ..Default::default()
        };
        let text = report.text();
        for want in [
            "2972:0047",
            "UAC 2.0, High speed",
            "Native DSD: Confirmed, table row (Our own test",
            "layout DSD_U32_BE, alt rule Lowest (interface 1 alt 3)",
            "DSD64, DSD512 (too big for its packets: DSD1024)",
            "RAW_DATA, 2 ch, 32 bits in 4 bytes",
            "Last stream: 705.6 kHz",
            "Mode chosen: Native",
        ] {
            assert!(text.contains(want), "{want:?} missing from:\n{text}");
        }
        assert!(text.trim_end().ends_with(&fixtures::q7_real().iter().map(|b| format!("{b:02x}")).collect::<String>()));
        assert_eq!(wire_line(DsdLayout::U32_BE, DsdRate::DSD512), "705.6 kHz × 32 bit (DSD_U32_BE)");
    }

    /// A DAC our driver couldn't take still gets a report, with why.
    #[test]
    fn a_failed_setup_has_a_report_too() {
        let r = DacReport { name: "Dongle".into(), setup_failed: Some("not a USB audio device".into()), ..Default::default() };
        let text = r.text();
        assert!(text.contains("Setup failed: not a USB audio device"));
        assert!(text.contains("Last stream: none yet"));
    }

    /// The listener's answer shows in the report at once, with what it made of the trust: as
    /// a fresh resolution with that answer says it.
    #[test]
    fn an_answer_shows_at_once() {
        let dev = parse(&fixtures::q7_real()).unwrap();
        let alts = &dev.functions[0].streams;
        // (Another firmware: no table row, the heuristic's Should work.)
        let r = resolve(dev.vendor_id, dev.product_id, 0x0105, alts, None, None);
        assert_eq!(r.trust, Trust::ShouldWork);
        let p = r.profile.unwrap();
        for answer in [Answer::Clean, Answer::Noise] {
            let heard = Heard { answer, layout: p.layout, interface: p.interface, alt_setting: p.alt_setting };
            let mut lines = NativeLines::new(&r, None);
            lines.hear(heard);
            let fresh = NativeLines::new(&resolve(dev.vendor_id, dev.product_id, 0x0105, alts, None, Some(heard)), Some(heard));
            assert_eq!((&lines.trust, &lines.why, &lines.heard), (&fresh.trust, &fresh.why, &fresh.heard), "{answer:?}");
        }
    }
}
