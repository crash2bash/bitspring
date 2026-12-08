//! What a USB DAC can play, from its raw descriptors.
//!
//! Input is what Android's `UsbDeviceConnection.getRawDescriptors()` returns (and what reading
//! the usbfs device node returns): the device descriptor, then every configuration with its
//! interfaces, class-specific descriptors and endpoints, concatenated.
//!
//! The bytes come from hardware we don't control, so every read is bounds-checked: a short or
//! nonsensical descriptor is skipped, never trusted, and nothing here can panic. Entity graphs
//! (clocks, units) are walked with a visited set and a budget, since garbage can make cycles.

use super::UsbAudioError;

// Descriptor types: USB 2.0 Table 9-5; class-specific ones from UAC 1.0 A.4 / UAC 2.0 A.8.
const DT_DEVICE: u8 = 0x01;
const DT_CONFIG: u8 = 0x02;
const DT_INTERFACE: u8 = 0x04;
const DT_ENDPOINT: u8 = 0x05;
const CS_INTERFACE: u8 = 0x24;
const CS_ENDPOINT: u8 = 0x25;

// Interface class / subclass / protocol: UAC 1.0 A.1–A.3, UAC 2.0 A.5–A.7.
const CLASS_AUDIO: u8 = 0x01;
const SUBCLASS_AUDIOCONTROL: u8 = 0x01;
const SUBCLASS_AUDIOSTREAMING: u8 = 0x02;
const PROTOCOL_UAC1: u8 = 0x00;
const PROTOCOL_UAC2: u8 = 0x20;
const PROTOCOL_UAC3: u8 = 0x30;

// AudioControl descriptor subtypes shared by both versions (UAC 1.0 A.5, UAC 2.0 A.9).
const AC_INPUT_TERMINAL: u8 = 0x02;
const AC_OUTPUT_TERMINAL: u8 = 0x03;
const AC_MIXER_UNIT: u8 = 0x04;
const AC_SELECTOR_UNIT: u8 = 0x05;
const AC_FEATURE_UNIT: u8 = 0x06;
// UAC 1.0 only.
const AC1_PROCESSING_UNIT: u8 = 0x07;
const AC1_EXTENSION_UNIT: u8 = 0x08;
// UAC 2.0 only.
const AC2_EFFECT_UNIT: u8 = 0x07;
const AC2_PROCESSING_UNIT: u8 = 0x08;
const AC2_EXTENSION_UNIT: u8 = 0x09;
const AC2_CLOCK_SOURCE: u8 = 0x0A;
const AC2_CLOCK_SELECTOR: u8 = 0x0B;
const AC2_CLOCK_MULTIPLIER: u8 = 0x0C;
const AC2_SAMPLE_RATE_CONVERTER: u8 = 0x0D;

// AudioStreaming subtypes (UAC 1.0 A.6, UAC 2.0 A.10) and endpoint subtype (A.8 / A.13).
const AS_GENERAL: u8 = 0x01;
const AS_FORMAT_TYPE: u8 = 0x02;
const EP_GENERAL: u8 = 0x01;
const FORMAT_TYPE_I: u8 = 0x01;

/// UAC 1.0 wFormatTag for PCM (Frmts10 A.1.1).
const UAC1_FORMAT_PCM: u16 = 0x0001;
/// UAC 2.0 bmFormats bits for Type I (Frmts20 A.2.1).
const UAC2_FORMAT_PCM: u32 = 1 << 0;
const UAC2_FORMAT_RAW_DATA: u32 = 1 << 31;

/// Terminal types 0x01xx are USB-side (Termt10 / Termt20 §2.1): streaming or vendor.
const TERMINAL_USB_CLASS: u16 = 0x0100;

/// Entities a clock tree or a signal path may visit before we call it garbage.
const WALK_BUDGET: usize = 64;

// ---------------------------------------------------------------------------------------------
// What the parser produces
// ---------------------------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UacVersion {
    Uac1,
    Uac2,
}

/// A USB audio device's playback side.
#[derive(Debug, Clone, PartialEq)]
pub struct UsbAudioDevice {
    pub vendor_id: u16,
    pub product_id: u16,
    /// bcdDevice: the device's release number, which firmware updates usually change (some
    /// DACs change how they carry native DSD with it).
    pub bcd_device: u16,
    /// Audio functions that can play, in descriptor order (usually exactly one).
    pub functions: Vec<AudioFunction>,
}

impl UsbAudioDevice {
    /// The function to play through: the first one, in the device's first configuration that
    /// has one. A device with several configurations runs the one the kernel set; check
    /// [`AudioFunction::configuration`] against it.
    pub fn playback(&self) -> Option<&AudioFunction> {
        self.functions.first()
    }
}

/// One AudioControl interface and the playback streams that belong to it.
#[derive(Debug, Clone, PartialEq)]
pub struct AudioFunction {
    /// bConfigurationValue of the configuration it lives in.
    pub configuration: u8,
    pub uac: UacVersion,
    /// The AudioControl interface number: the low byte of wIndex in entity requests.
    pub control_interface: u8,
    /// Alternate settings with an isochronous OUT data endpoint.
    pub streams: Vec<StreamAlt>,
}

/// What the samples of a stream are.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FormatKind {
    /// Linear PCM, signed, little-endian, left-justified in the subslot.
    Pcm,
    /// UAC 2.0 Type I RAW_DATA: on many XMOS-based DACs, native DSD.
    RawData,
    /// Anything else (float, 8-bit unsigned, A-law, AC-3, IEC 61937…): not played.
    Other,
}

/// Isochronous synchronisation type, bmAttributes bits 3..2 (USB 2.0 §9.6.6).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SyncType {
    None,
    /// The DAC runs its own clock and tells us its rate on a feedback endpoint.
    Asynchronous,
    /// The DAC locks to whatever rate we send: pace at the nominal rate.
    Adaptive,
    /// Locked to the bus's frame clock: pace at the nominal rate.
    Synchronous,
}

/// Whether a UAC 2.0 control exists and who may change it (a bmControls bit pair).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Access {
    None,
    ReadOnly,
    Programmable,
}

impl Access {
    /// A UAC 2.0 bit pair: 00 absent, 01 read-only, 11 host-programmable. 10 is invalid in
    /// the spec; Linux tests the two bits separately (bit 1 = writable), so we read it as
    /// programmable too.
    fn from_pair(bits: u32) -> Self {
        if bits & 0b10 != 0 {
            Self::Programmable
        } else if bits & 0b01 != 0 {
            Self::ReadOnly
        } else {
            Self::None
        }
    }

    /// A UAC 1.0 bit: present means it can be set (1.0 has no read-only controls).
    fn from_bit(present: bool) -> Self {
        if present { Self::Programmable } else { Self::None }
    }
}

/// The isochronous OUT endpoint the samples go to.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DataEndpoint {
    pub address: u8,
    /// Largest packet, in bytes per service interval: wMaxPacketSize bits 10..0 times
    /// (1 + the high-speed extra transactions in bits 12..11).
    pub max_packet_bytes: u32,
    /// bInterval: one packet every 2^(bInterval-1) (micro)frames.
    pub interval: u8,
    pub sync: SyncType,
    /// UAC 1.0: the rate is set on this endpoint (class-specific bmAttributes bit 0).
    pub sam_freq_control: bool,
    /// Only full packets (bmAttributes bit 7 of the class-specific descriptor).
    pub max_packets_only: bool,
}

/// The isochronous IN endpoint an asynchronous DAC reports its rate on.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FeedbackEndpoint {
    pub address: u8,
    pub max_packet_bytes: u32,
    pub interval: u8,
    /// UAC 1.0 bRefresh: a new value every 2^bRefresh frames (0 when not given).
    pub refresh: u8,
}

/// Sample rates an alternate setting takes.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AltRates {
    /// UAC 2.0: the rate belongs to the clock; ask it with a GET RANGE request.
    FromClock,
    /// UAC 1.0 Type I, discrete rates (bSamFreqType > 0).
    Discrete(Vec<u32>),
    /// UAC 1.0 Type I, any rate in min..=max (bSamFreqType = 0).
    Continuous { min: u32, max: u32 },
}

impl AltRates {
    /// Whether the descriptors allow `rate`. Always true for [`AltRates::FromClock`]: the
    /// clock's GET RANGE answer decides those.
    pub fn allows(&self, rate: u32) -> bool {
        match self {
            Self::FromClock => true,
            Self::Discrete(list) => list.contains(&rate),
            Self::Continuous { min, max } => (*min..=*max).contains(&rate),
        }
    }
}

/// Clock Source bmAttributes bits 1..0 (UAC 2.0 §4.7.2.1).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ClockKind {
    External,
    InternalFixed,
    InternalVariable,
    InternalProgrammable,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ClockSource {
    pub id: u8,
    pub kind: ClockKind,
    /// Synchronised to the bus's start-of-frame (bmAttributes bit 2).
    pub sof_synced: bool,
    /// The sampling frequency control: Programmable means SET CUR sets the rate.
    pub frequency: Access,
    /// The clock validity control.
    pub validity: Access,
}

/// The clock a stream runs from, as the descriptors wire it (UAC 2.0 only).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ClockNode {
    Source(ClockSource),
    /// A selector: CUR is the 1-based pin of `inputs` in use.
    Selector { id: u8, control: Access, inputs: Vec<ClockNode> },
    /// A multiplier: runs from `input` at a ratio its own requests report.
    Multiplier { id: u8, input: Box<ClockNode> },
    /// An id no clock entity has, or a loop.
    Missing(u8),
}

impl ClockNode {
    /// Every clock source this node can run from, in pin order.
    pub fn sources(&self) -> Vec<&ClockSource> {
        let mut out = Vec::new();
        self.collect_sources(&mut out);
        out
    }

    fn collect_sources<'a>(&'a self, out: &mut Vec<&'a ClockSource>) {
        match self {
            Self::Source(s) => out.push(s),
            Self::Selector { inputs, .. } => inputs.iter().for_each(|n| n.collect_sources(out)),
            Self::Multiplier { input, .. } => input.collect_sources(out),
            Self::Missing(_) => {}
        }
    }
}

/// Mute and volume of one feature unit channel.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FeatureControls {
    pub mute: Access,
    pub volume: Access,
    /// The bmaControls value as the descriptor gives it (UAC 1.0: one bit per control,
    /// UAC 2.0: a bit pair per control).
    pub raw: u32,
}

/// A feature unit on the path from the USB stream to an output terminal.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FeatureUnit {
    pub id: u8,
    /// Index 0 is the master channel, then logical channels 1, 2, …: the channel number
    /// (low byte of wValue) in volume and mute requests.
    pub channels: Vec<FeatureControls>,
}

/// One alternate setting of an AudioStreaming interface that plays.
#[derive(Debug, Clone, PartialEq)]
pub struct StreamAlt {
    pub interface: u8,
    pub alt_setting: u8,
    pub format: FormatKind,
    pub channels: u8,
    /// Bytes per sample on the wire: 2, 3 or 4 (bSubslotSize / bSubframeSize).
    pub subslot_bytes: u8,
    /// Significant bits, left-justified in the subslot (bBitResolution).
    pub bit_resolution: u8,
    pub rates: AltRates,
    pub endpoint: DataEndpoint,
    /// Explicit feedback endpoint, if the alt has one. An asynchronous endpoint without one
    /// takes its timing from a capture stream (implicit feedback).
    pub feedback: Option<FeedbackEndpoint>,
    /// bTerminalLink: the USB-streaming input terminal this stream feeds.
    pub terminal_link: u8,
    /// UAC 2.0: the clock the terminal runs from (None for UAC 1.0, or if not found).
    pub clock: Option<ClockNode>,
    /// Feature units between the stream's terminal and an output terminal, stream side first.
    pub feature_units: Vec<FeatureUnit>,
}

impl StreamAlt {
    /// Bytes of one frame (all channels) on the wire.
    pub fn frame_bytes(&self) -> u32 {
        u32::from(self.channels) * u32::from(self.subslot_bytes)
    }

    /// Whole frames that fit in one packet.
    pub fn max_frames_per_packet(&self) -> u32 {
        self.endpoint.max_packet_bytes.checked_div(self.frame_bytes()).unwrap_or(0)
    }
}

// ---------------------------------------------------------------------------------------------
// Parsing
// ---------------------------------------------------------------------------------------------

fn u16_at(d: &[u8], i: usize) -> Option<u16> {
    Some(u16::from_le_bytes(d.get(i..i + 2)?.try_into().ok()?))
}

fn u24_at(d: &[u8], i: usize) -> Option<u32> {
    let b = d.get(i..i + 3)?;
    Some(u32::from_le_bytes([b[0], b[1], b[2], 0]))
}

fn u32_at(d: &[u8], i: usize) -> Option<u32> {
    Some(u32::from_le_bytes(d.get(i..i + 4)?.try_into().ok()?))
}

/// Little-endian value of up to 4 bytes (bmaControls of any bControlSize).
fn le_bits(b: &[u8]) -> u32 {
    b.iter().take(4).enumerate().fold(0, |v, (i, &x)| v | u32::from(x) << (8 * i))
}

/// The descriptors in `raw`, each exactly bLength bytes. Stops at a bLength below 2 or one
/// running past the end: nothing after that can be framed reliably.
fn walk(raw: &[u8]) -> impl Iterator<Item = &[u8]> {
    let mut pos = 0;
    std::iter::from_fn(move || {
        let len = *raw.get(pos)? as usize;
        let d = raw.get(pos..pos + len).filter(|_| len >= 2)?;
        pos += len;
        Some(d)
    })
}

/// An AudioControl entity, reduced to what the clock and signal-path walks need.
#[derive(Debug, Clone)]
enum Entity {
    Input { id: u8, clock: u8 },
    Output { id: u8, terminal_type: u16, source: u8 },
    /// Mixer, selector, processing, extension, effect, rate converter: just their inputs.
    Unit { id: u8, sources: Vec<u8> },
    Feature { id: u8, source: u8, controls: Vec<u32> },
    ClockSource { id: u8, attributes: u8, controls: u8 },
    ClockSelector { id: u8, inputs: Vec<u8>, controls: u8 },
    ClockMultiplier { id: u8, source: u8 },
}

impl Entity {
    fn id(&self) -> u8 {
        match *self {
            Self::Input { id, .. }
            | Self::Output { id, .. }
            | Self::Unit { id, .. }
            | Self::Feature { id, .. }
            | Self::ClockSource { id, .. }
            | Self::ClockSelector { id, .. }
            | Self::ClockMultiplier { id, .. } => id,
        }
    }

    /// Entities whose output feeds this one (audio, not clock).
    fn audio_sources(&self) -> &[u8] {
        match self {
            Self::Output { source, .. } | Self::Feature { source, .. } => std::slice::from_ref(source),
            Self::Unit { sources, .. } => sources,
            _ => &[],
        }
    }
}

/// `bNrInPins` then that many source ids, starting at byte `at`.
fn pins(d: &[u8], at: usize) -> Option<Vec<u8>> {
    let n = *d.get(at)? as usize;
    Some(d.get(at + 1..at + 1 + n)?.to_vec())
}

/// A UAC 1.0 AudioControl descriptor (UAC 1.0 §4.3.2.1–4.3.2.7).
fn entity_uac1(d: &[u8]) -> Option<Entity> {
    let id = *d.get(3)?;
    Some(match *d.get(2)? {
        // bTerminalID, wTerminalType, bAssocTerminal, bNrChannels, wChannelConfig, …
        AC_INPUT_TERMINAL if d.len() >= 12 => Entity::Input { id, clock: 0 },
        // bTerminalID, wTerminalType, bAssocTerminal, bSourceID, iTerminal
        AC_OUTPUT_TERMINAL if d.len() >= 9 => Entity::Output { id, terminal_type: u16_at(d, 4)?, source: *d.get(7)? },
        // bUnitID, bNrInPins, baSourceID…
        AC_MIXER_UNIT | AC_SELECTOR_UNIT => Entity::Unit { id, sources: pins(d, 4)? },
        // bUnitID, bSourceID, bControlSize, bmaControls(0..=ch) of bControlSize bytes, iFeature
        AC_FEATURE_UNIT if d.len() >= 7 => {
            let size = *d.get(5)? as usize;
            let controls = match size {
                0 => Vec::new(),
                n => {
                    let count = (d.len() - 7) / n;
                    d.get(6..6 + count * n)?.chunks_exact(n).map(le_bits).collect()
                }
            };
            Entity::Feature { id, source: *d.get(4)?, controls }
        }
        // bUnitID, wProcessType / wExtensionCode, bNrInPins, baSourceID…
        AC1_PROCESSING_UNIT | AC1_EXTENSION_UNIT => Entity::Unit { id, sources: pins(d, 6)? },
        _ => return None,
    })
}

/// A UAC 2.0 AudioControl descriptor (UAC 2.0 §4.7.2.1–4.7.2.12).
fn entity_uac2(d: &[u8]) -> Option<Entity> {
    let id = *d.get(3)?;
    Some(match *d.get(2)? {
        // bTerminalID, wTerminalType, bAssocTerminal, bCSourceID, bNrChannels, …
        AC_INPUT_TERMINAL if d.len() >= 17 => Entity::Input { id, clock: *d.get(7)? },
        // bTerminalID, wTerminalType, bAssocTerminal, bSourceID, bCSourceID, bmControls, iTerminal
        AC_OUTPUT_TERMINAL if d.len() >= 12 => Entity::Output { id, terminal_type: u16_at(d, 4)?, source: *d.get(7)? },
        // bUnitID, bNrInPins, baSourceID…, …
        AC_MIXER_UNIT | AC_SELECTOR_UNIT => Entity::Unit { id, sources: pins(d, 4)? },
        // bUnitID, bSourceID, bmaControls(0..=ch) of 4 bytes, iFeature
        AC_FEATURE_UNIT if d.len() >= 6 => {
            let count = (d.len() - 6) / 4;
            let controls = d.get(5..5 + count * 4)?.as_chunks::<4>().0.iter().map(|c| u32::from_le_bytes(*c)).collect();
            Entity::Feature { id, source: *d.get(4)?, controls }
        }
        // bUnitID, wEffectType, bSourceID, …
        AC2_EFFECT_UNIT => Entity::Unit { id, sources: vec![*d.get(6)?] },
        // bUnitID, wProcessType / wExtensionCode, bNrInPins, baSourceID…
        AC2_PROCESSING_UNIT | AC2_EXTENSION_UNIT => Entity::Unit { id, sources: pins(d, 6)? },
        // bUnitID, bSourceID, bCSourceInID, bCSourceOutID, iSRC
        AC2_SAMPLE_RATE_CONVERTER => Entity::Unit { id, sources: vec![*d.get(4)?] },
        // bClockID, bmAttributes, bmControls, bAssocTerminal, iClockSource
        AC2_CLOCK_SOURCE if d.len() >= 8 => Entity::ClockSource { id, attributes: *d.get(4)?, controls: *d.get(5)? },
        // bClockID, bNrInPins, baCSourceID…, bmControls, iClockSelector
        AC2_CLOCK_SELECTOR => {
            let inputs = pins(d, 4)?;
            let controls = *d.get(5 + inputs.len())?;
            Entity::ClockSelector { id, inputs, controls }
        }
        // bClockID, bCSourceID, bmControls, iClockMultiplier
        AC2_CLOCK_MULTIPLIER if d.len() >= 7 => Entity::ClockMultiplier { id, source: *d.get(4)? },
        _ => return None,
    })
}

/// An endpoint descriptor of a streaming alt, plus its class-specific attributes.
#[derive(Debug, Clone, Copy)]
struct RawEndpoint {
    address: u8,
    attributes: u8,
    max_packet: u16,
    interval: u8,
    refresh: u8,
    synch_address: u8,
    /// bmAttributes of the CS_ENDPOINT EP_GENERAL descriptor that followed it.
    cs_attributes: u8,
}

impl RawEndpoint {
    fn is_iso(&self) -> bool {
        self.attributes & 0x03 == 0x01
    }
    fn is_in(&self) -> bool {
        self.address & 0x80 != 0
    }
    /// Usage type bits 5..4: 01 = explicit feedback (USB 2.0 §9.6.6).
    fn is_feedback(&self) -> bool {
        (self.attributes >> 4) & 0x03 == 0x01
    }
    /// Bytes per service interval: high-speed endpoints may carry 1 + bits 12..11
    /// transactions per microframe (USB 2.0 §5.9.2, §9.6.6). Linux reads the reserved
    /// value 3 as four transactions; so do we.
    fn max_packet_bytes(&self) -> u32 {
        let base = u32::from(self.max_packet & 0x07FF);
        base * (1 + u32::from((self.max_packet >> 11) & 0x03))
    }
}

/// What one AudioStreaming alt setting said, before it is checked and resolved.
#[derive(Debug, Clone, Default)]
struct RawAlt {
    interface: u8,
    alt_setting: u8,
    terminal_link: Option<u8>,
    format: Option<FormatKind>,
    channels: u8,
    subslot: u8,
    resolution: u8,
    rates: Option<AltRates>,
    endpoints: Vec<RawEndpoint>,
}

impl RawAlt {
    /// UAC 1.0 AS_GENERAL (§4.5.2): bTerminalLink, bDelay, wFormatTag.
    /// FORMAT_TYPE Type I (Frmts10 §2.2.5): bFormatType, bNrChannels, bSubframeSize,
    /// bBitResolution, bSamFreqType, tSamFreq…
    fn class_uac1(&mut self, d: &[u8]) -> Option<()> {
        match *d.get(2)? {
            AS_GENERAL if d.len() >= 7 => {
                self.terminal_link = Some(*d.get(3)?);
                let pcm = u16_at(d, 5)? == UAC1_FORMAT_PCM;
                self.format = Some(if pcm { FormatKind::Pcm } else { FormatKind::Other });
            }
            AS_FORMAT_TYPE if d.len() >= 8 && *d.get(3)? == FORMAT_TYPE_I => {
                self.channels = *d.get(4)?;
                self.subslot = *d.get(5)?;
                self.resolution = *d.get(6)?;
                self.rates = Some(match *d.get(7)? {
                    0 => AltRates::Continuous { min: u24_at(d, 8)?, max: u24_at(d, 11)? },
                    n => AltRates::Discrete((0..n as usize).map_while(|i| u24_at(d, 8 + 3 * i)).collect()),
                });
            }
            _ => {}
        }
        Some(())
    }

    /// UAC 2.0 AS_GENERAL (§4.9.2): bTerminalLink, bmControls, bFormatType, bmFormats,
    /// bNrChannels, …  FORMAT_TYPE Type I (Frmts20 §2.3.1.6): bFormatType, bSubslotSize,
    /// bBitResolution.
    fn class_uac2(&mut self, d: &[u8]) -> Option<()> {
        match *d.get(2)? {
            AS_GENERAL if d.len() >= 16 => {
                self.terminal_link = Some(*d.get(3)?);
                let formats = u32_at(d, 6)?;
                // RAW_DATA means "not PCM", so it wins over a PCM bit set beside it.
                self.format = Some(match *d.get(5)? {
                    FORMAT_TYPE_I if formats & UAC2_FORMAT_RAW_DATA != 0 => FormatKind::RawData,
                    FORMAT_TYPE_I if formats & UAC2_FORMAT_PCM != 0 => FormatKind::Pcm,
                    _ => FormatKind::Other,
                });
                self.channels = *d.get(10)?;
            }
            AS_FORMAT_TYPE if d.len() >= 6 && *d.get(3)? == FORMAT_TYPE_I => {
                self.subslot = *d.get(4)?;
                self.resolution = *d.get(5)?;
            }
            _ => {}
        }
        Some(())
    }

    /// Standard endpoint (USB 2.0 §9.6.6); UAC 1.0 audio endpoints add bRefresh and
    /// bSynchAddress (UAC 1.0 §4.6.1.1, §4.6.2.1).
    fn endpoint(&mut self, d: &[u8]) -> Option<()> {
        self.endpoints.push(RawEndpoint {
            address: *d.get(2)?,
            attributes: *d.get(3)?,
            max_packet: u16_at(d, 4)?,
            interval: *d.get(6)?,
            refresh: d.get(7).copied().unwrap_or(0),
            synch_address: d.get(8).copied().unwrap_or(0),
            cs_attributes: 0,
        });
        Some(())
    }

    /// The checked, resolved alt, or None if it doesn't play (capture, no data endpoint,
    /// no AS_GENERAL).
    fn finish(self, uac: UacVersion, entities: &[Entity]) -> Option<StreamAlt> {
        let data = *self.endpoints.iter().find(|e| e.is_iso() && !e.is_in() && !e.is_feedback())?;
        let terminal_link = self.terminal_link?;
        // UAC 1.0 names the feedback endpoint in bSynchAddress (direction bit sometimes
        // missing on some devices); UAC 2.0 marks it by usage type.
        let synch = data.synch_address | 0x80;
        let feedback = self
            .endpoints
            .iter()
            .filter(|e| e.is_iso() && e.is_in())
            .find(|e| data.synch_address != 0 && e.address == synch)
            .or_else(|| self.endpoints.iter().find(|e| e.is_iso() && e.is_in() && e.is_feedback()))
            .map(|e| FeedbackEndpoint {
                address: e.address,
                max_packet_bytes: e.max_packet_bytes(),
                interval: e.interval,
                refresh: e.refresh,
            });
        let mut format = self.format.unwrap_or(FormatKind::Other);
        // A layout we can't frame is not one we play.
        let sane = (1..=4).contains(&self.subslot)
            && self.channels > 0
            && self.resolution > 0
            && u32::from(self.resolution) <= 8 * u32::from(self.subslot);
        if !sane {
            format = FormatKind::Other;
        }
        let rates = match uac {
            UacVersion::Uac2 => AltRates::FromClock,
            UacVersion::Uac1 => self.rates.unwrap_or(AltRates::Discrete(Vec::new())),
        };
        let clock = match uac {
            UacVersion::Uac2 => input_clock(entities, terminal_link).map(|id| clock_node(entities, id, &mut 0, &mut Vec::new())),
            UacVersion::Uac1 => None,
        };
        Some(StreamAlt {
            interface: self.interface,
            alt_setting: self.alt_setting,
            format,
            channels: self.channels,
            subslot_bytes: self.subslot,
            bit_resolution: self.resolution,
            rates,
            endpoint: DataEndpoint {
                address: data.address,
                max_packet_bytes: data.max_packet_bytes(),
                interval: data.interval,
                sync: match (data.attributes >> 2) & 0x03 {
                    1 => SyncType::Asynchronous,
                    2 => SyncType::Adaptive,
                    3 => SyncType::Synchronous,
                    _ => SyncType::None,
                },
                // UAC 1.0 §4.6.1.2: bit 0 = sampling frequency control. UAC 2.0 has no such
                // bit (the clock owns the rate) and its bit 0 is reserved.
                sam_freq_control: uac == UacVersion::Uac1 && data.cs_attributes & 0x01 != 0,
                max_packets_only: data.cs_attributes & 0x80 != 0,
            },
            feedback,
            terminal_link,
            clock,
            feature_units: feature_path(entities, terminal_link, uac),
        })
    }
}

/// The clock entity a UAC 2.0 input terminal runs from.
fn input_clock(entities: &[Entity], terminal: u8) -> Option<u8> {
    entities.iter().find_map(|e| match *e {
        Entity::Input { id, clock, .. } if id == terminal => Some(clock),
        _ => None,
    })
}

/// The clock tree under entity `id`. `budget` caps the nodes built and `path` stops loops,
/// so garbage can neither recurse forever nor blow up a selector-of-selectors.
fn clock_node(entities: &[Entity], id: u8, budget: &mut usize, path: &mut Vec<u8>) -> ClockNode {
    *budget += 1;
    if *budget > WALK_BUDGET || path.contains(&id) {
        return ClockNode::Missing(id);
    }
    let Some(entity) = entities.iter().find(|e| e.id() == id) else { return ClockNode::Missing(id) };
    path.push(id);
    let node = match entity {
        &Entity::ClockSource { id, attributes, controls } => ClockNode::Source(ClockSource {
            id,
            kind: match attributes & 0x03 {
                0 => ClockKind::External,
                1 => ClockKind::InternalFixed,
                2 => ClockKind::InternalVariable,
                _ => ClockKind::InternalProgrammable,
            },
            sof_synced: attributes & 0x04 != 0,
            frequency: Access::from_pair(u32::from(controls)),
            validity: Access::from_pair(u32::from(controls) >> 2),
        }),
        Entity::ClockSelector { id, inputs, controls } => ClockNode::Selector {
            id: *id,
            control: Access::from_pair(u32::from(*controls)),
            inputs: inputs.iter().map(|&i| clock_node(entities, i, budget, path)).collect(),
        },
        &Entity::ClockMultiplier { id, source } => {
            ClockNode::Multiplier { id, input: Box::new(clock_node(entities, source, budget, path)) }
        }
        _ => ClockNode::Missing(id),
    };
    path.pop();
    node
}

/// Feature units on the way from input terminal `from` to an output terminal that isn't
/// USB-side (that one would be a capture path), stream side first.
fn feature_path(entities: &[Entity], from: u8, uac: UacVersion) -> Vec<FeatureUnit> {
    let mut visited = Vec::new();
    let mut path = Vec::new();
    let outputs = entities.iter().filter_map(|e| match *e {
        Entity::Output { id, terminal_type, .. } if terminal_type & 0xFF00 != TERMINAL_USB_CLASS => Some(id),
        _ => None,
    });
    for out in outputs {
        if reaches(entities, out, from, &mut visited, &mut path) {
            break;
        }
    }
    path.iter()
        .filter_map(|&id| match entities.iter().find(|e| e.id() == id) {
            Some(Entity::Feature { id, controls, .. }) => Some(FeatureUnit {
                id: *id,
                channels: controls.iter().map(|&raw| feature_controls(raw, uac)).collect(),
            }),
            _ => None,
        })
        .collect()
}

/// Depth-first, backwards along audio sources from `at` to `target`. On success `path` holds
/// the entities passed, nearest to `target` first. `visited` is shared across searches: what
/// couldn't reach the target once can't later either, and it also bounds the work.
fn reaches(entities: &[Entity], at: u8, target: u8, visited: &mut Vec<u8>, path: &mut Vec<u8>) -> bool {
    if at == target {
        return true;
    }
    if visited.contains(&at) || visited.len() >= WALK_BUDGET {
        return false;
    }
    visited.push(at);
    let Some(entity) = entities.iter().find(|e| e.id() == at) else { return false };
    for &source in entity.audio_sources() {
        if reaches(entities, source, target, visited, path) {
            path.push(at);
            return true;
        }
    }
    false
}

/// Mute is the first control, volume the second (UAC 1.0 §4.3.2.5: one bit each; UAC 2.0
/// §4.7.2.8: a bit pair each).
fn feature_controls(raw: u32, uac: UacVersion) -> FeatureControls {
    match uac {
        UacVersion::Uac1 => FeatureControls {
            mute: Access::from_bit(raw & 0x01 != 0),
            volume: Access::from_bit(raw & 0x02 != 0),
            raw,
        },
        UacVersion::Uac2 => FeatureControls { mute: Access::from_pair(raw), volume: Access::from_pair(raw >> 2), raw },
    }
}

/// An AudioControl interface being read, with the streams that follow it.
#[derive(Debug)]
struct RawFunction {
    configuration: u8,
    uac: UacVersion,
    control_interface: u8,
    entities: Vec<Entity>,
    alts: Vec<RawAlt>,
}

/// Where the descriptor walk is: which interface the class-specific descriptors belong to.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Within {
    Nothing,
    Control,
    Streaming,
}

#[derive(Debug)]
struct Parser {
    configuration: u8,
    within: Within,
    functions: Vec<RawFunction>,
    /// The function streaming interfaces attach to: the last AudioControl interface in this
    /// configuration (descriptors list a function's AC interface before its AS ones).
    function: Option<usize>,
    alt: Option<RawAlt>,
    saw_uac3: bool,
    unknown_protocol: Option<u8>,
}

impl Parser {
    fn end_interface(&mut self) {
        if let (Some(alt), Some(f)) = (self.alt.take(), self.function) {
            self.functions[f].alts.push(alt);
        }
    }

    fn feed(&mut self, d: &[u8]) -> Option<()> {
        match d[1] {
            DT_CONFIG => {
                self.end_interface();
                self.configuration = *d.get(5)?;
                self.function = None;
                self.within = Within::Nothing;
            }
            DT_INTERFACE => {
                self.end_interface();
                self.within = Within::Nothing;
                let (number, alt, endpoints) = (*d.get(2)?, *d.get(3)?, *d.get(4)?);
                let (class, subclass, protocol) = (*d.get(5)?, *d.get(6)?, *d.get(7)?);
                if class != CLASS_AUDIO {
                    return Some(());
                }
                match subclass {
                    // Alternate settings of an AC interface would only repeat it.
                    SUBCLASS_AUDIOCONTROL if alt == 0 => {
                        self.function = None;
                        let uac = match protocol {
                            PROTOCOL_UAC1 => UacVersion::Uac1,
                            PROTOCOL_UAC2 => UacVersion::Uac2,
                            PROTOCOL_UAC3 => {
                                self.saw_uac3 = true;
                                return Some(());
                            }
                            other => {
                                self.unknown_protocol = Some(other);
                                return Some(());
                            }
                        };
                        self.functions.push(RawFunction {
                            configuration: self.configuration,
                            uac,
                            control_interface: number,
                            entities: Vec::new(),
                            alts: Vec::new(),
                        });
                        self.function = Some(self.functions.len() - 1);
                        self.within = Within::Control;
                    }
                    SUBCLASS_AUDIOSTREAMING if self.function.is_some() => {
                        self.within = Within::Streaming;
                        // Alt 0 (no endpoints) is the idle setting.
                        if endpoints > 0 {
                            self.alt = Some(RawAlt { interface: number, alt_setting: alt, ..Default::default() });
                        }
                    }
                    _ => {}
                }
            }
            CS_INTERFACE => {
                let f = &mut self.functions[self.function?];
                match self.within {
                    Within::Control => {
                        let entity = match f.uac {
                            UacVersion::Uac1 => entity_uac1(d),
                            UacVersion::Uac2 => entity_uac2(d),
                        }?;
                        // Id 0 is reserved ("undefined") in both versions.
                        if entity.id() != 0 {
                            f.entities.push(entity);
                        }
                    }
                    Within::Streaming => match f.uac {
                        UacVersion::Uac1 => self.alt.as_mut()?.class_uac1(d)?,
                        UacVersion::Uac2 => self.alt.as_mut()?.class_uac2(d)?,
                    },
                    Within::Nothing => {}
                }
            }
            DT_ENDPOINT if d.len() >= 7 => self.alt.as_mut()?.endpoint(d)?,
            // UAC 1.0 §4.6.1.2 / UAC 2.0 §4.10.1.2: bmAttributes at byte 3.
            CS_ENDPOINT if d.get(2) == Some(&EP_GENERAL) => {
                let ep = self.alt.as_mut()?.endpoints.last_mut()?;
                ep.cs_attributes = *d.get(3)?;
            }
            _ => {}
        }
        Some(())
    }
}

/// Read a device's playback capabilities from its raw descriptors.
pub fn parse(raw: &[u8]) -> Result<UsbAudioDevice, UsbAudioError> {
    let mut descriptors = walk(raw);
    // Device descriptor (USB 2.0 §9.6.1): idVendor at 8, idProduct at 10, bcdDevice at 12.
    let device = descriptors.next().filter(|d| d.len() >= 18 && d[1] == DT_DEVICE).ok_or(UsbAudioError::NotADevice)?;
    let (vendor_id, product_id) = (u16_at(device, 8).unwrap_or(0), u16_at(device, 10).unwrap_or(0));
    let bcd_device = u16_at(device, 12).unwrap_or(0);

    let mut parser = Parser {
        configuration: 0,
        within: Within::Nothing,
        functions: Vec::new(),
        function: None,
        alt: None,
        saw_uac3: false,
        unknown_protocol: None,
    };
    for d in descriptors {
        // A descriptor too short for its own fields is skipped; the walk goes on.
        let _ = parser.feed(d);
    }
    parser.end_interface();

    let any_function = !parser.functions.is_empty();
    let functions: Vec<AudioFunction> = parser
        .functions
        .into_iter()
        .map(|f| AudioFunction {
            configuration: f.configuration,
            uac: f.uac,
            control_interface: f.control_interface,
            streams: f.alts.into_iter().filter_map(|a| a.finish(f.uac, &f.entities)).collect(),
        })
        .filter(|f| !f.streams.is_empty())
        .collect();
    if functions.is_empty() {
        return Err(if any_function {
            UsbAudioError::NoPlayback
        } else if parser.saw_uac3 {
            UsbAudioError::Uac3Unsupported
        } else if let Some(p) = parser.unknown_protocol {
            UsbAudioError::UnknownProtocol(p)
        } else {
            UsbAudioError::NotAudio
        });
    }
    Ok(UsbAudioDevice { vendor_id, product_id, bcd_device, functions })
}

#[cfg(test)]
mod tests {
    use super::super::fixtures;
    use super::*;

    fn source(id: u8, kind: ClockKind, frequency: Access, validity: Access) -> ClockNode {
        ClockNode::Source(ClockSource { id, kind, sof_synced: false, frequency, validity })
    }

    fn controls(mute: Access, volume: Access, raw: u32) -> FeatureControls {
        FeatureControls { mute, volume, raw }
    }

    #[test]
    fn q7_like_uac2_device() {
        let dev = parse(&fixtures::q7_like()).unwrap();
        assert_eq!((dev.vendor_id, dev.product_id), (0x2972, 0x0047));
        assert_eq!(dev.functions.len(), 1, "the HID interface is not audio");
        let f = dev.playback().unwrap();
        assert_eq!((f.configuration, f.uac, f.control_interface), (1, UacVersion::Uac2, 0));
        let layouts: Vec<_> = f.streams.iter().map(|s| (s.alt_setting, s.format, s.subslot_bytes, s.bit_resolution)).collect();
        assert_eq!(
            layouts,
            [(1, FormatKind::Pcm, 4, 24), (2, FormatKind::Pcm, 2, 16), (3, FormatKind::Pcm, 4, 32), (4, FormatKind::RawData, 4, 32)]
        );

        let s = &f.streams[0];
        assert_eq!((s.interface, s.channels, s.terminal_link), (1, 2, 0x02));
        assert_eq!(s.rates, AltRates::FromClock);
        assert_eq!(
            s.endpoint,
            DataEndpoint {
                address: 0x01,
                max_packet_bytes: 776,
                interval: 1,
                sync: SyncType::Asynchronous,
                sam_freq_control: false,
                max_packets_only: false,
            }
        );
        assert_eq!(s.feedback, Some(FeedbackEndpoint { address: 0x81, max_packet_bytes: 4, interval: 4, refresh: 0 }));
        assert_eq!(s.max_frames_per_packet(), 97);
        assert_eq!(f.streams[1].max_frames_per_packet(), 97);
        assert_eq!(
            s.clock,
            Some(source(0x29, ClockKind::InternalProgrammable, Access::Programmable, Access::ReadOnly))
        );
        let (master, channel) = (controls(Access::Programmable, Access::Programmable, 0x0F), controls(Access::None, Access::Programmable, 0x0C));
        assert_eq!(s.feature_units, [FeatureUnit { id: 0x0A, channels: vec![master, channel, channel] }]);
    }

    /// The FiiO Q7's real descriptors (see [`fixtures::q7_real`]).
    #[test]
    fn q7_real_dump() {
        let raw = fixtures::q7_real();
        assert_eq!(raw.len(), 600);
        let dev = parse(&raw).unwrap();
        assert_eq!((dev.vendor_id, dev.product_id), (0x2972, 0x0047));
        // Two configurations with the same value and contents: two equal functions; the DFU
        // (class 0xFE) and HID interfaces are not audio.
        assert_eq!(dev.functions.len(), 2);
        assert_eq!(dev.functions[0], dev.functions[1]);
        let f = dev.playback().unwrap();
        assert_eq!((f.configuration, f.uac, f.control_interface), (1, UacVersion::Uac2, 0));

        // Interface 1: alt 1 PCM 32 bits in 4 bytes, alt 2 PCM 16 in 2, alt 3 RAW_DATA (native
        // DSD) 32 in 4; each with the same endpoints.
        let layouts: Vec<_> =
            f.streams.iter().map(|s| (s.interface, s.alt_setting, s.format, s.channels, s.subslot_bytes, s.bit_resolution)).collect();
        assert_eq!(
            layouts,
            [(1, 1, FormatKind::Pcm, 2, 4, 32), (1, 2, FormatKind::Pcm, 2, 2, 16), (1, 3, FormatKind::RawData, 2, 4, 32)]
        );
        let packets: Vec<u32> = f.streams.iter().map(|s| s.endpoint.max_packet_bytes).collect();
        assert_eq!(packets, [776, 388, 776]);
        // The clock: selector 0x28 (one pin) in front of programmable source 0x29.
        let clock = ClockNode::Selector {
            id: 0x28,
            control: Access::Programmable,
            inputs: vec![source(0x29, ClockKind::InternalProgrammable, Access::Programmable, Access::ReadOnly)],
        };
        for s in &f.streams {
            assert_eq!(s.rates, AltRates::FromClock);
            assert_eq!(s.terminal_link, 0x02);
            assert_eq!(
                (s.endpoint.address, s.endpoint.interval, s.endpoint.sync, s.endpoint.sam_freq_control, s.endpoint.max_packets_only),
                (0x01, 1, SyncType::Asynchronous, false, false)
            );
            assert_eq!(s.feedback, Some(FeedbackEndpoint { address: 0x81, max_packet_bytes: 4, interval: 4, refresh: 0 }));
            assert_eq!(s.clock.as_ref(), Some(&clock));
            // The input terminal goes straight to the output terminal: no feature unit, so no
            // volume or mute on the USB side (the Q7's own knob is the volume).
            assert!(s.feature_units.is_empty());
        }
        assert_eq!(f.streams[0].max_frames_per_packet(), 97);
        assert_eq!(f.streams[1].max_frames_per_packet(), 97);
    }

    /// The first 400 hex characters of the real dump (a log line cut short): no panic, and
    /// what is whole is read.
    #[test]
    fn q7_real_truncated() {
        let raw = fixtures::q7_real();
        let dev = parse(&raw[..200]).unwrap();
        assert_eq!((dev.vendor_id, dev.product_id), (0x2972, 0x0047));
        let f = dev.playback().unwrap();
        assert_eq!((f.uac, f.control_interface), (UacVersion::Uac2, 0));
        let s = &f.streams[0];
        assert_eq!((s.alt_setting, s.format, s.channels, s.subslot_bytes, s.bit_resolution), (1, FormatKind::Pcm, 2, 4, 32));
        assert_eq!((s.endpoint.address, s.endpoint.sync), (0x01, SyncType::Asynchronous));
        assert_eq!(s.feedback.map(|f| f.address), Some(0x81));
        for len in 0..raw.len() {
            let _ = parse(&raw[..len]);
        }
    }

    #[test]
    fn uac1_adaptive_dongle() {
        let dev = parse(&fixtures::uac1_adaptive_dongle()).unwrap();
        let f = dev.playback().unwrap();
        assert_eq!((f.uac, f.control_interface), (UacVersion::Uac1, 0));
        assert_eq!(f.streams.len(), 1, "the microphone is capture");
        let s = &f.streams[0];
        assert_eq!((s.interface, s.alt_setting, s.format, s.channels, s.subslot_bytes, s.bit_resolution), (1, 1, FormatKind::Pcm, 2, 2, 16));
        assert_eq!(s.rates, AltRates::Discrete(vec![44_100, 48_000]));
        assert!(s.rates.allows(48_000) && !s.rates.allows(96_000));
        assert_eq!(s.endpoint.sync, SyncType::Adaptive);
        assert!(s.endpoint.sam_freq_control);
        assert_eq!((s.endpoint.max_packet_bytes, s.feedback, s.clock.clone()), (196, None, None));
        let master = controls(Access::Programmable, Access::Programmable, 0x03);
        let none = controls(Access::None, Access::None, 0);
        assert_eq!(s.feature_units, [FeatureUnit { id: 2, channels: vec![master, none, none] }]);
    }

    #[test]
    fn uac1_async_with_synch_address() {
        let dev = parse(&fixtures::uac1_async_24bit()).unwrap();
        let streams = &dev.playback().unwrap().streams;
        assert_eq!(streams.len(), 2);
        let s = &streams[0];
        assert_eq!((s.subslot_bytes, s.bit_resolution), (3, 24));
        assert_eq!(s.rates, AltRates::Discrete(vec![44_100, 48_000, 88_200, 96_000]));
        assert_eq!(s.endpoint.sync, SyncType::Asynchronous);
        assert_eq!(s.max_frames_per_packet(), 97);
        assert_eq!(s.feedback, Some(FeedbackEndpoint { address: 0x81, max_packet_bytes: 3, interval: 1, refresh: 2 }));
        assert_eq!(streams[1].rates, AltRates::Continuous { min: 44_100, max: 96_000 });
        assert!(streams[1].rates.allows(64_000) && !streams[1].rates.allows(192_000));
        // Through the selector unit to the feature unit with 2-byte controls.
        let master = controls(Access::Programmable, Access::None, 0x0001);
        let channel = controls(Access::None, Access::Programmable, 0x0002);
        assert_eq!(s.feature_units, [FeatureUnit { id: 5, channels: vec![master, channel, channel] }]);
    }

    #[test]
    fn uac2_clock_selector() {
        let dev = parse(&fixtures::uac2_clock_selector()).unwrap();
        let s = &dev.playback().unwrap().streams[0];
        let programmable = |id| source(id, ClockKind::InternalProgrammable, Access::Programmable, Access::ReadOnly);
        let clock = s.clock.as_ref().unwrap();
        assert_eq!(*clock, ClockNode::Selector { id: 0x12, control: Access::Programmable, inputs: vec![programmable(0x10), programmable(0x11)] });
        assert_eq!(clock.sources().iter().map(|c| c.id).collect::<Vec<_>>(), [0x10, 0x11]);
        assert_eq!(s.feature_units[0].channels[0], controls(Access::ReadOnly, Access::None, 0x01));
        assert_eq!((s.endpoint.address, s.feedback.unwrap().address), (0x02, 0x82));
        assert_eq!(s.max_frames_per_packet(), 49);
    }

    #[test]
    fn clock_loops_and_multipliers() {
        let dev = parse(&fixtures::uac2_clock_loop()).unwrap();
        let s = &dev.playback().unwrap().streams[0];
        let external = source(0x22, ClockKind::External, Access::ReadOnly, Access::None);
        assert_eq!(
            s.clock,
            Some(ClockNode::Selector {
                id: 0x20,
                control: Access::ReadOnly,
                inputs: vec![ClockNode::Missing(0x20), ClockNode::Multiplier { id: 0x21, input: Box::new(external) }],
            })
        );
        assert_eq!((s.endpoint.sync, s.feedback), (SyncType::Synchronous, None));
        assert!(s.feature_units.is_empty());
    }

    #[test]
    fn errors() {
        assert_eq!(parse(&[]), Err(UsbAudioError::NotADevice));
        assert_eq!(parse(&fixtures::q7_like()[..17]), Err(UsbAudioError::NotADevice));
        assert_eq!(parse(&fixtures::q7_like()[..18]), Err(UsbAudioError::NotAudio));
        assert_eq!(parse(&fixtures::uac3_only()), Err(UsbAudioError::Uac3Unsupported));
        // Cut before the first streaming alt: an AudioControl interface, nothing to play.
        let q7 = fixtures::q7_like();
        let first_alt = q7.windows(4).position(|w| w == [9, 0x04, 1, 1]).unwrap();
        assert_eq!(parse(&q7[..first_alt]), Err(UsbAudioError::NoPlayback));
        let mut odd = q7.clone();
        let ac = odd.windows(4).position(|w| w == [9, 0x04, 0, 0]).unwrap();
        odd[ac + 7] = 0x10;
        assert_eq!(parse(&odd), Err(UsbAudioError::UnknownProtocol(0x10)));
    }

    #[test]
    fn several_configurations() {
        let mut raw = fixtures::uac1_adaptive_dongle();
        let mut second = fixtures::q7_like().split_off(18);
        second[5] = 2; // bConfigurationValue
        raw.extend(second);
        let dev = parse(&raw).unwrap();
        let found: Vec<_> = dev.functions.iter().map(|f| (f.configuration, f.uac, f.streams.len())).collect();
        assert_eq!(found, [(1, UacVersion::Uac1, 1), (2, UacVersion::Uac2, 4)]);
    }

    #[test]
    fn high_bandwidth_packets() {
        // 1024 bytes × (1 + 2 extra transactions) per microframe.
        let ep = RawEndpoint { address: 1, attributes: 5, max_packet: 0x1400, interval: 1, refresh: 0, synch_address: 0, cs_attributes: 0 };
        assert_eq!(ep.max_packet_bytes(), 3072);
        let mut q7 = fixtures::q7_like();
        let at = q7.windows(4).position(|w| w == [7, 0x05, 0x01, 0x05]).unwrap();
        q7[at + 4..at + 6].copy_from_slice(&(0x0800u16 | 400).to_le_bytes());
        assert_eq!(parse(&q7).unwrap().functions[0].streams[0].endpoint.max_packet_bytes, 800);
    }

    /// Hostile bytes: every truncation, random corruptions and random noise must parse to
    /// a result or an error, never a panic or a hang.
    #[test]
    fn garbage_never_panics() {
        let mut x = 0x9E37_79B9_7F4A_7C15u64;
        let mut rand = move || {
            x ^= x << 13;
            x ^= x >> 7;
            x ^= x << 17;
            x
        };
        for fixture in fixtures::all() {
            for len in 0..fixture.len() {
                let _ = parse(&fixture[..len]);
            }
            for _ in 0..3000 {
                let mut bytes = fixture.clone();
                for _ in 0..1 + rand() % 6 {
                    let at = (rand() % bytes.len() as u64) as usize;
                    bytes[at] = rand() as u8;
                }
                let _ = parse(&bytes);
            }
        }
        // Noise behind a valid device descriptor, with small bLengths so it frames.
        let head = &fixtures::q7_like()[..18];
        for _ in 0..3000 {
            let mut bytes = head.to_vec();
            for _ in 0..rand() % 80 {
                let len = 2 + (rand() % 20) as u8;
                bytes.push(len);
                bytes.push([0x02, 0x04, 0x05, 0x24, 0x25][(rand() % 5) as usize]);
                bytes.extend((2..len).map(|_| [0x00, 0x01, 0x02, 0x20, rand() as u8][(rand() % 5) as usize]));
            }
            let _ = parse(&bytes);
        }
    }
}
