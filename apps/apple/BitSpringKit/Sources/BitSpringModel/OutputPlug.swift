import Foundation

// Outputs coming and going on a computer (Android's OutputPlug.kt and OutputsGone.kt, with a
// computer's own rules): the music moves to a DAC or headphones plugged in; what plays on an
// output that goes pauses rather than going on from the speakers, and the output is picked again
// once it is back. The Windows app's OutputPlug.cs is the same, rule for rule.

/// What the core says when the system's outputs changed (the `outputs` event): the uids of those
/// plugged in or switched on; none when some only went, or came back after a moment.
struct OutputsChange: Decodable, Sendable {
    let arrived: [String]
}

/// A Mac's own speakers (its headphone jack is an output of its own, "BuiltInHeadphoneOutputDevice").
/// Elsewhere a built-in output can't be told from another.
private func isSpeaker(_ d: Device) -> Bool {
    d.transport == "BuiltIn" && !d.uid.hasPrefix("BuiltInHeadphone")
}

/// A headset's voice channel (Bluetooth's 8 to 24 kHz, while its microphone is in use) is no
/// output for music.
private func isVoiceOnly(_ d: Device) -> Bool { d.nominalRate > 0 && d.nominalRate < 32_000 }

/// The output of those that `arrived` which takes the sound from the one `selected`, or nil to
/// stay there. DACs and headphones do; a display, AirPlay or a virtual device that turns up does
/// not, nor a Mac's own speakers (its lid opened). A wire comes before Bluetooth: Bluetooth
/// takes the sound only from the speakers, or from other Bluetooth. Nor does anything take it
/// from a network player, AirPlay, or a virtual or aggregate device, which are set up on purpose.
func pluggedOutput(_ arrived: [String], devices: [Device], selected: String) -> Device? {
    guard let current = devices.first(where: { $0.uid == selected }), !current.network,
        !["AirPlay", "Aggregate", "Virtual"].contains(current.transport)
    else { return nil }
    func rank(_ d: Device) -> Int? {
        switch d.transport {
        case "Usb", "Thunderbolt": 0
        case "BuiltIn": d.uid.hasPrefix("BuiltInSpeaker") ? nil : 1
        case "Bluetooth": isSpeaker(current) || current.transport == "Bluetooth" ? 2 : nil
        default: nil
        }
    }
    let ranked: [(device: Device, rank: Int)] = devices.compactMap { d in
        guard arrived.contains(d.uid), d.uid != selected, !d.network, !isVoiceOnly(d), let r = rank(d) else { return nil }
        return (d, r)
    }
    // (One device may bring several outputs: the system's own choice among them.)
    return ranked.min { a, b in
        a.rank != b.rank ? a.rank < b.rank : a.device.isDefault && !b.device.isDefault
    }?.device
}

/// "Play when headphones are connected" is meant for `d`: headphones or a DAC. Not a display or
/// AirPlay that is back, nor the speakers.
func playsWhenPlugged(_ d: Device) -> Bool {
    guard !d.network, !isVoiceOnly(d) else { return false }
    return ["Usb", "Thunderbolt", "Bluetooth"].contains(d.transport) || d.transport == "BuiltIn" && !d.uid.hasPrefix("BuiltInSpeaker")
}

/// The output left behind, back as `d`: picked again? Nil: not yet (a headset in a call). Not when
/// Bluetooth would take music that `plays` by now over a wire (`current`).
func comesBack(_ d: Device, to current: Device?, plays: Bool) -> Bool? {
    if isVoiceOnly(d) { return nil }
    guard d.transport == "Bluetooth", plays, let current else { return true }
    return isSpeaker(current) || current.transport == "Bluetooth"
}

/// The output picked, listed `before` and not `after`: it went. Not a network player, which
/// comes and goes from the list.
func goneOutput(before: [Device], after: [Device], selected: String) -> Device? {
    guard let d = before.first(where: { $0.uid == selected }), !d.network else { return nil }
    return after.contains { $0.uid == selected } ? nil : d
}
