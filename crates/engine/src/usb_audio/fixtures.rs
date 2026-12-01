//! Descriptor sets for the tests. [`q7_real`] is a real device's dump (a FiiO Q7); the others
//! are built by hand field by field from the specifications (USB 2.0 ch. 9, UAC 1.0 ch. 4,
//! UAC 2.0 ch. 4, Frmts10 / Frmts20): the Q7-like one was written from what Android's
//! `dumpsys usb` shows of a Q7 (ids, endpoints, packet sizes) and the usual XMOS layout for
//! the rest, before the real dump was captured. Vendor 0x1209 is
//! pid.codes, used here for made-up devices.

const PCM: u32 = 1 << 0;
const RAW_DATA: u32 = 1 << 31;

// ---------------------------------------------------------------------------------------------
// Standard descriptors (USB 2.0 §9.6)
// ---------------------------------------------------------------------------------------------

/// Device: bLength, bDescriptorType, bcdUSB, class / subclass / protocol, bMaxPacketSize0,
/// idVendor, idProduct, bcdDevice, iManufacturer, iProduct, iSerialNumber, bNumConfigurations.
fn device(vendor: u16, product: u16, class: [u8; 3]) -> Vec<u8> {
    let mut d = vec![18, 0x01, 0x00, 0x02, class[0], class[1], class[2], 64];
    d.extend(vendor.to_le_bytes());
    d.extend(product.to_le_bytes());
    d.extend([0x00, 0x01, 1, 2, 3, 1]);
    d
}

/// Configuration: bLength, bDescriptorType, wTotalLength, bNumInterfaces,
/// bConfigurationValue, iConfiguration, bmAttributes, bMaxPower; then everything in it.
fn config(value: u8, interfaces: u8, body: &[&[u8]]) -> Vec<u8> {
    let body = body.concat();
    let mut d = vec![9, 0x02];
    d.extend(((9 + body.len()) as u16).to_le_bytes());
    d.extend([interfaces, value, 0, 0x80, 50]);
    d.extend(body);
    d
}

/// Interface association (ECN): bFirstInterface, bInterfaceCount, function class audio,
/// subclass undefined, protocol (0x20 = UAC 2.0), iFunction.
fn iad(first: u8, count: u8, protocol: u8) -> Vec<u8> {
    vec![8, 0x0B, first, count, 0x01, 0x00, protocol, 0]
}

/// Interface: bInterfaceNumber, bAlternateSetting, bNumEndpoints, class, subclass,
/// protocol, iInterface.
fn interface_of(number: u8, alt: u8, endpoints: u8, class: u8, subclass: u8, protocol: u8) -> Vec<u8> {
    vec![9, 0x04, number, alt, endpoints, class, subclass, protocol, 0]
}

/// An audio interface (class 0x01).
fn interface(number: u8, alt: u8, endpoints: u8, subclass: u8, protocol: u8) -> Vec<u8> {
    interface_of(number, alt, endpoints, 0x01, subclass, protocol)
}

/// Endpoint: bEndpointAddress, bmAttributes, wMaxPacketSize, bInterval.
fn endpoint(address: u8, attributes: u8, max_packet: u16, interval: u8) -> Vec<u8> {
    let mut d = vec![7, 0x05, address, attributes];
    d.extend(max_packet.to_le_bytes());
    d.push(interval);
    d
}

/// UAC 1.0 audio endpoint (§4.6.1.1, §4.6.2.1): the standard fields plus bRefresh and
/// bSynchAddress.
fn endpoint9(address: u8, attributes: u8, max_packet: u16, interval: u8, refresh: u8, synch: u8) -> Vec<u8> {
    let mut d = endpoint(address, attributes, max_packet, interval);
    d[0] = 9;
    d.extend([refresh, synch]);
    d
}

// ---------------------------------------------------------------------------------------------
// UAC 2.0 class-specific descriptors
// ---------------------------------------------------------------------------------------------

/// AC header (§4.7.2): bcdADC 2.00, bCategory (0x08 I/O box), wTotalLength of the header and
/// all units, bmControls; then the units.
fn ac2_header(units: &[&[u8]]) -> Vec<u8> {
    let units = units.concat();
    let mut d = vec![9, 0x24, 0x01, 0x00, 0x02, 0x08];
    d.extend(((9 + units.len()) as u16).to_le_bytes());
    d.push(0x00);
    d.extend(units);
    d
}

/// Clock source (§4.7.2.1): bClockID, bmAttributes, bmControls, bAssocTerminal, iClockSource.
fn clock_source(id: u8, attributes: u8, controls: u8) -> Vec<u8> {
    vec![8, 0x24, 0x0A, id, attributes, controls, 0, 0]
}

/// Clock selector (§4.7.2.2): bClockID, bNrInPins, baCSourceID…, bmControls, iClockSelector.
fn clock_selector(id: u8, inputs: &[u8], controls: u8) -> Vec<u8> {
    let mut d = vec![7 + inputs.len() as u8, 0x24, 0x0B, id, inputs.len() as u8];
    d.extend(inputs);
    d.extend([controls, 0]);
    d
}

/// Clock multiplier (§4.7.2.3): bClockID, bCSourceID, bmControls (numerator and
/// denominator read-only), iClockMultiplier.
fn clock_multiplier(id: u8, source: u8) -> Vec<u8> {
    vec![7, 0x24, 0x0C, id, source, 0x05, 0]
}

/// Input terminal (§4.7.2.4): bTerminalID, wTerminalType, bAssocTerminal, bCSourceID,
/// bNrChannels, bmChannelConfig, iChannelNames, bmControls, iTerminal.
fn input_terminal2(id: u8, terminal_type: u16, clock: u8, channels: u8) -> Vec<u8> {
    let mut d = vec![17, 0x24, 0x02, id];
    d.extend(terminal_type.to_le_bytes());
    d.extend([0, clock, channels]);
    d.extend(if channels == 2 { 0x3u32 } else { 0 }.to_le_bytes());
    d.extend([0, 0, 0, 0]);
    d
}

/// Output terminal (§4.7.2.5): bTerminalID, wTerminalType, bAssocTerminal, bSourceID,
/// bCSourceID, bmControls, iTerminal.
fn output_terminal2(id: u8, terminal_type: u16, source: u8, clock: u8) -> Vec<u8> {
    let mut d = vec![12, 0x24, 0x03, id];
    d.extend(terminal_type.to_le_bytes());
    d.extend([0, source, clock, 0, 0, 0]);
    d
}

/// Feature unit (§4.7.2.8): bUnitID, bSourceID, bmaControls(0..=ch) of 4 bytes, iFeature.
fn feature_unit2(id: u8, source: u8, controls: &[u32]) -> Vec<u8> {
    let mut d = vec![6 + 4 * controls.len() as u8, 0x24, 0x06, id, source];
    controls.iter().for_each(|c| d.extend(c.to_le_bytes()));
    d.push(0);
    d
}

/// AS general (§4.9.2): bTerminalLink, bmControls, bFormatType (I), bmFormats, bNrChannels,
/// bmChannelConfig, iChannelNames.
fn as_general2(link: u8, formats: u32, channels: u8) -> Vec<u8> {
    let mut d = vec![16, 0x24, 0x01, link, 0x00, 0x01];
    d.extend(formats.to_le_bytes());
    d.push(channels);
    d.extend(if channels == 2 { 0x3u32 } else { 0 }.to_le_bytes());
    d.push(0);
    d
}

/// Type I format (Frmts20 §2.3.1.6): bFormatType, bSubslotSize, bBitResolution.
fn format_type_i2(subslot: u8, resolution: u8) -> Vec<u8> {
    vec![6, 0x24, 0x02, 0x01, subslot, resolution]
}

/// CS isochronous data endpoint (§4.10.1.2): bmAttributes, bmControls, bLockDelayUnits,
/// wLockDelay.
fn cs_endpoint2() -> Vec<u8> {
    vec![8, 0x25, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00]
}

// ---------------------------------------------------------------------------------------------
// UAC 1.0 class-specific descriptors
// ---------------------------------------------------------------------------------------------

/// AC header (§4.3.2): bcdADC 1.00, wTotalLength, bInCollection, baInterfaceNr…; then units.
fn ac1_header(streaming: &[u8], units: &[&[u8]]) -> Vec<u8> {
    let units = units.concat();
    let len = 8 + streaming.len();
    let mut d = vec![len as u8, 0x24, 0x01, 0x00, 0x01];
    d.extend(((len + units.len()) as u16).to_le_bytes());
    d.push(streaming.len() as u8);
    d.extend(streaming);
    d.extend(units);
    d
}

/// Input terminal (§4.3.2.1): bTerminalID, wTerminalType, bAssocTerminal, bNrChannels,
/// wChannelConfig, iChannelNames, iTerminal.
fn input_terminal1(id: u8, terminal_type: u16, channels: u8) -> Vec<u8> {
    let mut d = vec![12, 0x24, 0x02, id];
    d.extend(terminal_type.to_le_bytes());
    d.extend([0, channels]);
    d.extend(if channels == 2 { 0x3u16 } else { 0 }.to_le_bytes());
    d.extend([0, 0]);
    d
}

/// Output terminal (§4.3.2.2): bTerminalID, wTerminalType, bAssocTerminal, bSourceID,
/// iTerminal.
fn output_terminal1(id: u8, terminal_type: u16, source: u8) -> Vec<u8> {
    let mut d = vec![9, 0x24, 0x03, id];
    d.extend(terminal_type.to_le_bytes());
    d.extend([0, source, 0]);
    d
}

/// Feature unit (§4.3.2.5): bUnitID, bSourceID, bControlSize, bmaControls(0..=ch) of
/// bControlSize bytes, iFeature.
fn feature_unit1(id: u8, source: u8, size: u8, controls: &[u32]) -> Vec<u8> {
    let mut d = vec![7 + size * controls.len() as u8, 0x24, 0x06, id, source, size];
    controls.iter().for_each(|c| d.extend(&c.to_le_bytes()[..size as usize]));
    d.push(0);
    d
}

/// Selector unit (§4.3.2.4): bUnitID, bNrInPins, baSourceID…, iSelector.
fn selector_unit1(id: u8, sources: &[u8]) -> Vec<u8> {
    let mut d = vec![6 + sources.len() as u8, 0x24, 0x05, id, sources.len() as u8];
    d.extend(sources);
    d.push(0);
    d
}

/// AS general (§4.5.2): bTerminalLink, bDelay, wFormatTag.
fn as_general1(link: u8, format_tag: u16) -> Vec<u8> {
    let mut d = vec![7, 0x24, 0x01, link, 1];
    d.extend(format_tag.to_le_bytes());
    d
}

/// Type I format, discrete rates (Frmts10 §2.2.5): bFormatType, bNrChannels, bSubframeSize,
/// bBitResolution, bSamFreqType = n, tSamFreq[n] of 3 bytes.
fn format_type_i1(channels: u8, subframe: u8, resolution: u8, rates: &[u32]) -> Vec<u8> {
    let mut d = vec![8 + 3 * rates.len() as u8, 0x24, 0x02, 0x01, channels, subframe, resolution, rates.len() as u8];
    rates.iter().for_each(|r| d.extend(&r.to_le_bytes()[..3]));
    d
}

/// Type I format, continuous (bSamFreqType = 0): tLowerSamFreq, tUpperSamFreq.
fn format_type_i1_continuous(channels: u8, subframe: u8, resolution: u8, min: u32, max: u32) -> Vec<u8> {
    let mut d = vec![14, 0x24, 0x02, 0x01, channels, subframe, resolution, 0];
    d.extend(&min.to_le_bytes()[..3]);
    d.extend(&max.to_le_bytes()[..3]);
    d
}

/// CS isochronous data endpoint (§4.6.1.2): bmAttributes, bLockDelayUnits, wLockDelay.
fn cs_endpoint1(attributes: u8) -> Vec<u8> {
    vec![7, 0x25, 0x01, attributes, 0, 0, 0]
}

// ---------------------------------------------------------------------------------------------
// Devices
// ---------------------------------------------------------------------------------------------

/// (a) A FiiO Q7-like XMOS UAC 2.0 DAC, high speed, asynchronous with explicit feedback.
/// Clock source 0x29 (internal, programmable) → USB input terminal 0x02 → feature unit 0x0A
/// (master mute + volume, per-channel volume) → headphone output 0x14. Interface 1 alts:
/// 1 = 24-bit in 4 bytes, 2 = 16-bit in 2 bytes, 3 = 32-bit, 4 = RAW_DATA (native DSD).
/// Endpoint 0x01: isochronous async OUT, 776 bytes (97 frames of 8 bytes: 768 kHz + 1),
/// bInterval 1; feedback 0x81: 4 bytes, bInterval 4. Interface 2 is a HID interface.
pub fn q7_like() -> Vec<u8> {
    let ac = ac2_header(&[
        &clock_source(0x29, 0x03, 0x07),
        &input_terminal2(0x02, 0x0101, 0x29, 2),
        &feature_unit2(0x0A, 0x02, &[0x0F, 0x0C, 0x0C]),
        &output_terminal2(0x14, 0x0302, 0x0A, 0x29),
    ]);
    let alt = |n: u8, formats: u32, subslot: u8, resolution: u8, max_packet: u16| {
        [
            interface(1, n, 2, 0x02, 0x20),
            as_general2(0x02, formats, 2),
            format_type_i2(subslot, resolution),
            endpoint(0x01, 0x05, max_packet, 1),
            cs_endpoint2(),
            endpoint(0x81, 0x11, 4, 4),
        ]
        .concat()
    };
    let mut d = device(0x2972, 0x0047, [0xEF, 0x02, 0x01]);
    d.extend(config(
        1,
        3,
        &[
            &iad(0, 2, 0x20),
            &interface(0, 0, 0, 0x01, 0x20),
            &ac,
            &interface(1, 0, 0, 0x02, 0x20),
            &alt(1, PCM, 4, 24, 776),
            &alt(2, PCM, 2, 16, 388),
            &alt(3, PCM, 4, 32, 776),
            &alt(4, RAW_DATA, 4, 32, 776),
            &interface_of(2, 0, 1, 0x03, 0x00, 0x00),
            &[9, 0x21, 0x11, 0x01, 0x00, 0x01, 0x22, 0x20, 0x00], // HID descriptor
            &endpoint(0x83, 0x03, 64, 8),
        ],
    ));
    d
}

/// (b) A UAC 1.0 full-speed adaptive USB dongle: 16-bit stereo at 44.1 / 48 kHz out, and a
/// mono microphone in (interface 2) that must not be taken for playback. Playback path:
/// input terminal 1 → feature unit 2 (master mute + volume) → speaker 3.
pub fn uac1_adaptive_dongle() -> Vec<u8> {
    let ac = ac1_header(
        &[1, 2],
        &[
            &input_terminal1(1, 0x0101, 2),
            &feature_unit1(2, 1, 1, &[0x03, 0x00, 0x00]),
            &output_terminal1(3, 0x0301, 2),
            &input_terminal1(4, 0x0201, 1),
            &output_terminal1(5, 0x0101, 4),
        ],
    );
    let mut d = device(0x1209, 0x0001, [0, 0, 0]);
    d.extend(config(
        1,
        3,
        &[
            &interface(0, 0, 0, 0x01, 0x00),
            &ac,
            &interface(1, 0, 0, 0x02, 0x00),
            &interface(1, 1, 1, 0x02, 0x00),
            &as_general1(1, 0x0001),
            &format_type_i1(2, 2, 16, &[44_100, 48_000]),
            &endpoint9(0x01, 0x09, 196, 1, 0, 0),
            &cs_endpoint1(0x01),
            &interface(2, 0, 0, 0x02, 0x00),
            &interface(2, 1, 1, 0x02, 0x00),
            &as_general1(5, 0x0001),
            &format_type_i1(1, 2, 16, &[48_000]),
            &endpoint9(0x82, 0x05, 96, 1, 0, 0),
            &cs_endpoint1(0x01),
        ],
    ));
    d
}

/// (c) A UAC 1.0 full-speed asynchronous DAC with a feedback endpoint named by bSynchAddress
/// (the feedback endpoint itself carries no usage type, as in UAC 1.0). Alt 1: 24-bit in
/// 3 bytes at 44.1–96 kHz (582 bytes = 97 frames); alt 2: 16-bit, continuous 44.1–96 kHz.
/// The path goes through a selector unit to a feature unit with 2-byte controls.
pub fn uac1_async_24bit() -> Vec<u8> {
    let ac = ac1_header(
        &[1],
        &[
            &input_terminal1(1, 0x0101, 2),
            &selector_unit1(4, &[1]),
            &feature_unit1(5, 4, 2, &[0x0001, 0x0002, 0x0002]),
            &output_terminal1(3, 0x0302, 5),
        ],
    );
    let alt = |n: u8, format: Vec<u8>, max_packet: u16| {
        [
            interface(1, n, 2, 0x02, 0x00),
            as_general1(1, 0x0001),
            format,
            endpoint9(0x01, 0x05, max_packet, 1, 0, 0x81),
            cs_endpoint1(0x01),
            endpoint9(0x81, 0x01, 3, 1, 2, 0),
        ]
        .concat()
    };
    let mut d = device(0x1209, 0x0002, [0, 0, 0]);
    d.extend(config(
        1,
        2,
        &[
            &interface(0, 0, 0, 0x01, 0x00),
            &ac,
            &interface(1, 0, 0, 0x02, 0x00),
            &alt(1, format_type_i1(2, 3, 24, &[44_100, 48_000, 88_200, 96_000]), 582),
            &alt(2, format_type_i1_continuous(2, 2, 16, 44_100, 96_000), 388),
        ],
    ));
    d
}

/// (d) A UAC 2.0 high-speed DAC whose clock selector 0x12 picks between two programmable
/// clock sources, 0x10 (44.1 kHz family) and 0x11 (48 kHz family). Path: input terminal
/// 0x01 → feature unit 0x05 (read-only master mute, per-channel volume) → speaker 0x06.
/// Alt 1: 24-bit in 3 bytes; alt 2: 16-bit. Endpoint 0x02 OUT, feedback 0x82.
pub fn uac2_clock_selector() -> Vec<u8> {
    let ac = ac2_header(&[
        &clock_source(0x10, 0x03, 0x07),
        &clock_source(0x11, 0x03, 0x07),
        &clock_selector(0x12, &[0x10, 0x11], 0x03),
        &input_terminal2(0x01, 0x0101, 0x12, 2),
        &feature_unit2(0x05, 0x01, &[0x01, 0x0C, 0x0C]),
        &output_terminal2(0x06, 0x0301, 0x05, 0x12),
    ]);
    let alt = |n: u8, subslot: u8, resolution: u8, max_packet: u16| {
        [
            interface(1, n, 2, 0x02, 0x20),
            as_general2(0x01, PCM, 2),
            format_type_i2(subslot, resolution),
            endpoint(0x02, 0x05, max_packet, 1),
            cs_endpoint2(),
            endpoint(0x82, 0x11, 4, 4),
        ]
        .concat()
    };
    let mut d = device(0x1209, 0x0003, [0xEF, 0x02, 0x01]);
    d.extend(config(
        1,
        2,
        &[
            &iad(0, 2, 0x20),
            &interface(0, 0, 0, 0x01, 0x20),
            &ac,
            &interface(1, 0, 0, 0x02, 0x20),
            &alt(1, 3, 24, 294),
            &alt(2, 2, 16, 196),
        ],
    ));
    d
}

/// (e) A UAC 2.0 high-speed DAC whose feature unit 0x0B reports its volume but won't let the
/// host set it: master and both channels read-only (bit pair 01), mute programmable on the
/// master. Path: input terminal 0x02 → feature unit 0x0B → headphones 0x0C. One alt: 24-bit in
/// 4 bytes. Endpoint 0x01 OUT, feedback 0x81.
pub fn uac2_read_only_volume() -> Vec<u8> {
    let ac = ac2_header(&[
        &clock_source(0x29, 0x03, 0x07),
        &input_terminal2(0x02, 0x0101, 0x29, 2),
        &feature_unit2(0x0B, 0x02, &[0x07, 0x04, 0x04]),
        &output_terminal2(0x0C, 0x0302, 0x0B, 0x29),
    ]);
    let mut d = device(0x1209, 0x0007, [0xEF, 0x02, 0x01]);
    d.extend(config(
        1,
        2,
        &[
            &iad(0, 2, 0x20),
            &interface(0, 0, 0, 0x01, 0x20),
            &ac,
            &interface(1, 0, 0, 0x02, 0x20),
            &interface(1, 1, 2, 0x02, 0x20),
            &as_general2(0x02, PCM, 2),
            &format_type_i2(4, 24),
            &endpoint(0x01, 0x05, 392, 1),
            &cs_endpoint2(),
            &endpoint(0x81, 0x11, 4, 4),
        ],
    ));
    d
}

/// A UAC 2.0 device that only plays 8 channels.
pub fn uac2_eight_channel() -> Vec<u8> {
    let ac = ac2_header(&[
        &clock_source(0x29, 0x03, 0x07),
        &input_terminal2(0x02, 0x0101, 0x29, 8),
        &output_terminal2(0x14, 0x0301, 0x02, 0x29),
    ]);
    let mut d = device(0x1209, 0x0004, [0xEF, 0x02, 0x01]);
    d.extend(config(
        1,
        2,
        &[
            &interface(0, 0, 0, 0x01, 0x20),
            &ac,
            &interface(1, 0, 0, 0x02, 0x20),
            &interface(1, 1, 2, 0x02, 0x20),
            &as_general2(0x02, PCM, 8),
            &format_type_i2(4, 24),
            &endpoint(0x01, 0x05, 32 * 7, 1),
            &cs_endpoint2(),
            &endpoint(0x81, 0x11, 4, 4),
        ],
    ));
    d
}

/// A UAC 2.0 clock tree with a loop and a multiplier: selector 0x20 lists itself and
/// multiplier 0x21, which runs from external clock 0x22 (frequency read-only).
pub fn uac2_clock_loop() -> Vec<u8> {
    let ac = ac2_header(&[
        &clock_selector(0x20, &[0x20, 0x21], 0x01),
        &clock_multiplier(0x21, 0x22),
        &clock_source(0x22, 0x00, 0x01),
        &input_terminal2(0x02, 0x0101, 0x20, 2),
        &output_terminal2(0x03, 0x0301, 0x02, 0x20),
    ]);
    let mut d = device(0x1209, 0x0005, [0xEF, 0x02, 0x01]);
    d.extend(config(
        1,
        2,
        &[
            &interface(0, 0, 0, 0x01, 0x20),
            &ac,
            &interface(1, 0, 0, 0x02, 0x20),
            &interface(1, 1, 1, 0x02, 0x20),
            &as_general2(0x02, PCM, 2),
            &format_type_i2(4, 24),
            &endpoint(0x01, 0x0D, 392, 1),
            &cs_endpoint2(),
        ],
    ));
    d
}

/// A UAC 3.0 device (AudioControl protocol 0x30) and nothing else.
pub fn uac3_only() -> Vec<u8> {
    let mut d = device(0x1209, 0x0006, [0xEF, 0x02, 0x01]);
    d.extend(config(
        1,
        2,
        &[
            &interface(0, 0, 0, 0x01, 0x30),
            &interface(1, 0, 0, 0x02, 0x30),
            &interface(1, 1, 1, 0x02, 0x30),
            &endpoint(0x01, 0x05, 392, 1),
        ],
    ));
    d
}

/// The FiiO Q7's descriptors: real, captured 2026-11-30 from Android's
/// `UsbDeviceConnection.getRawDescriptors()` (600 bytes, as our log printed them in hex).
/// The device descriptor says two configurations, and the firmware gives both the same
/// bConfigurationValue (1) and the same contents.
pub const Q7_REAL_HEX: &str = concat!(
    "12010002ef02014072294700040101030202090223010401008000080b00020100200009040000000101200309240100",
    "020836000008240a290307000908240b2801290308112402020101002802000000000b0000060c240314010300022800",
    "00000904010000010220040904010102010220041024010200010100000002000000000b062402010420070501050803",
    "010825010000020800070581110400040904010202010220041024010200010100000002000000000b06240201021007",
    "0501058401010825010000020800070581110400040904010302010220041024010200010000008002000000000b0624",
    "02010420070501050803010825010000020800070581110400040904020000fe01010a092107fa004000100109040300",
    "010300000e09211001000122150007058303400008090223010401008000080b00020100200009040000000101200309",
    "240100020836000008240a290307000908240b2801290308112402020101002802000000000b0000060c240314010300",
    "02280000000904010000010220040904010102010220041024010200010100000002000000000b062402010420070501",
    "050803010825010000020800070581110400040904010202010220041024010200010100000002000000000b06240201",
    "021007050105840101082501000002080007058111040004090401030201022004102401020001000000800200000000",
    "0b062402010420070501050803010825010000020800070581110400040904020000fe01010a092107fa004000100109",
    "040300010300000e09211001000122150007058303400008",
);

/// [`Q7_REAL_HEX`] as bytes.
pub fn q7_real() -> Vec<u8> {
    hex(Q7_REAL_HEX)
}

fn hex(s: &str) -> Vec<u8> {
    (0..s.len()).step_by(2).map(|i| u8::from_str_radix(&s[i..i + 2], 16).unwrap()).collect()
}

/// Every fixture, for tests that run over all of them.
pub fn all() -> Vec<Vec<u8>> {
    vec![
        q7_real(),
        q7_like(),
        uac1_adaptive_dongle(),
        uac1_async_24bit(),
        uac2_clock_selector(),
        uac2_read_only_volume(),
        uac2_eight_channel(),
        uac2_clock_loop(),
        uac3_only(),
    ]
}
