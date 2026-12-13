import Foundation

// Bit-perfect mode, per output (Android's bitPerfectOffer in core/Enhancers.kt, for the Apple
// outputs): one switch where the output is picked that passes the output's processing, EQ,
// crossfade and fades by, keeps them for when it is off again, and plays the file's own samples
// at its own rate. The core does the passing by (`set_bit_perfect_outputs`); this says where it
// can be had and why not elsewhere.

/// What Bit-perfect mode does on an output, or why it can't be had there. Its raw value names
/// the sentence: `bp.help.*` where it is possible, `bp.no.*` where not (``textKey``).
///
/// - ``exclusive``: the Mac takes the output for itself (Core Audio's exclusive, "hog" mode) at
///   the file's own rate, with no processing. The Mac's "Exclusive access" switch comes on with it.
/// - ``phone``: an iPhone's USB DAC at the file's own rate, with no processing. iOS has no
///   exclusive mode; on a wired output it runs at the rate the app asks for.
/// - ``network``: no processing (the player at the other end does the rest).
///
/// The others can't: the iPhone's speaker (``phoneSpeaker``: the iPhone's own rate whatever the
/// file's), Bluetooth (compressed again on the way), AirPlay (the receiver's own rate), HDMI from
/// an iPhone (the receiver's own rate, as on Android), a virtual or combined output on the Mac
/// (``virtual``: the system mixes there), and no output at all (``none``).
public enum BitPerfectOffer: String, Sendable, CaseIterable {
    case exclusive, phone, network
    case phoneSpeaker, bluetooth, airplay, hdmi, virtual, none

    public var possible: Bool { self == .exclusive || self == .phone || self == .network }

    /// The line under the switch where it is possible (`bp.help.*`), or why it can't be had
    /// there (`bp.no.*`).
    public var textKey: String { possible ? "bp.help.\(rawValue)" : "bp.no.\(rawValue)" }
}

/// ``BitPerfectOffer`` for `device` on `platform`. Device.transport is the engine's Transport by
/// name (crates/engine/src/output.rs): on the Mac what Core Audio says of the device
/// (coreaudio.rs `transport_from_raw`), on the iPhone the route's port (ios_out.rs
/// `current_route`). iOS names a USB DAC's port after the jack the DAC declares, so a DAC comes up
/// as "Usb" or as the headphones ("BuiltIn", but not named "Speaker"): wired outputs the core asks
/// the file's own rate of. The speaker is the one "BuiltIn" output the engine names "Speaker".
/// Not "Other(0)": the engine puts every port it doesn't know there, a line out but CarPlay too
/// (the car's own rate, not wired), so nothing there is promised.
public func bitPerfectOffer(_ device: Device?, platform: Platform = .current) -> BitPerfectOffer {
    guard let device else { return .none }
    if device.network { return .network }
    switch device.transport {
    case "Bluetooth": return .bluetooth
    case "AirPlay": return .airplay
    default: break
    }
    switch platform {
    case .mac:
        if device.transport == "Aggregate" || device.transport == "Virtual" { return .virtual }
        // (The engine's `can_be_bit_perfect`: built-in, USB, HDMI, DisplayPort, Thunderbolt and the rest.)
        return device.bitPerfectCapable ? .exclusive : .none
    case .iPhone:
        if device.transport == "Hdmi" { return .hdmi }
        if device.transport == "BuiltIn" && device.name.trimmingCharacters(in: .whitespacesAndNewlines) == "Speaker" { return .phoneSpeaker }
        if device.transport == "Usb" || device.transport == "BuiltIn" { return .phone }
        return .none
    }
}

extension PlayerStore {
    /// The header's word for the processing: in Bit-perfect mode none of it plays, the lossy
    /// corrections neither (the core passes it all by), whatever is kept for the output.
    public var enhancerStateKeys: [String] {
        bitPerfectMode ? ["enh.off"] : triggerStateKeys(dsp, eqName: eqName)
    }

    /// The way to Bit-perfect mode under the signal's verdict: something plays that isn't
    /// bit-perfect, on an output that can have the mode and isn't in it. (Something playing: the
    /// track shown at the start, before the core has opened it, has no signal yet.)
    public var offersBitPerfectMode: Bool {
        liveNow != nil && !testing && !bitPerfectMode && signal != .bitPerfect && bitPerfectOffer(picked, platform: platform).possible
    }
}
