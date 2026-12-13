namespace BitSpring.Model;

// Bit-perfect mode, per output (Android's Enhancers.kt bitPerfectOffer, for Windows' outputs):
// one switch that passes the output's processing, EQ, crossfade and fades by (the core does it:
// set_bit_perfect_outputs), and on this computer's outputs takes them for the app alone (WASAPI
// exclusive), at the file's own rate. The settings kept for the output stay as they are, for
// when the mode is off again.

/// <summary>
/// What Bit-perfect mode does on an output, or why it can't be had there. <see cref="Exclusive"/>:
/// one of this computer's outputs (USB, built in, HDMI and the rest the engine can play to
/// untouched): WASAPI exclusive, no processing. <see cref="Network"/>: no processing (the player
/// at the other end does the rest). The others can't: <see cref="Bluetooth"/> (compressed again
/// on the way), <see cref="Virtual"/> (a virtual or combined output, which Windows mixes),
/// <see cref="AirPlay"/> (the receiver's own rate), <see cref="None"/> (no output).
/// </summary>
public enum BitPerfectOffer
{
    Exclusive,
    Network,
    Bluetooth,
    Virtual,
    AirPlay,
    None,
}

/// <summary>The rules of Bit-perfect mode as plain functions, for the panels and the tests.</summary>
public static class BitPerfectMode
{
    /// <summary>
    /// <see cref="BitPerfectOffer"/> for <paramref name="device"/>, by the engine's Transport
    /// (<c>Device.Transport</c>, by name): what <c>Transport::can_be_bit_perfect</c> refuses can't
    /// have the mode, everything else of this computer's is played exclusive. (Windows reports
    /// Usb, BuiltIn, Hdmi, Bluetooth, Virtual and Other(n): wasapi_out.rs <c>transport</c>.)
    /// </summary>
    public static BitPerfectOffer Offer(Device? device) => device switch
    {
        null => BitPerfectOffer.None,
        { Network: true } => BitPerfectOffer.Network,
        { Transport: "Bluetooth" } => BitPerfectOffer.Bluetooth,
        { Transport: "Virtual" or "Aggregate" } => BitPerfectOffer.Virtual,
        { Transport: "AirPlay" } => BitPerfectOffer.AirPlay,
        _ => BitPerfectOffer.Exclusive,
    };

    /// <summary>The mode can be turned on there.</summary>
    public static bool Possible(this BitPerfectOffer offer) => offer is BitPerfectOffer.Exclusive or BitPerfectOffer.Network;

    /// <summary>
    /// What the switch says it does (<c>bp.help.*</c>), or why there is none (<c>bp.no.*</c>).
    /// </summary>
    public static string TextKey(this BitPerfectOffer offer) => offer switch
    {
        BitPerfectOffer.Exclusive => "bp.help.exclusive",
        BitPerfectOffer.Network => "bp.help.network",
        BitPerfectOffer.Bluetooth => "bp.no.bluetooth",
        BitPerfectOffer.Virtual => "bp.no.virtual",
        BitPerfectOffer.AirPlay => "bp.no.airplay",
        _ => "bp.no.none",
    };

    /// <summary>
    /// The mode on one of this computer's outputs is WASAPI exclusive: one kept from before
    /// exclusive access was turned off (the app stopped between the two) is out of it, and stays
    /// out when exclusive access comes back. A network player's stays.
    /// </summary>
    public static IReadOnlyList<string> KeptWith(IReadOnlyList<string> saved, bool exclusive, Func<string, bool> isNetwork) =>
        exclusive ? saved : [.. saved.Where(isNetwork)];

    /// <summary>
    /// What the Enhancers panel says while the mode passes the output's processing by: nothing
    /// kept (<c>bp.bypassedNothing</c>), or what comes back when it is off (<c>bp.bypassedKept</c>).
    /// </summary>
    public static string BypassedHelp(Strings s, DspSettings kept, string? eqName)
    {
        var on = Enhancers.ActiveProcessing(kept, eqName);
        return on.Count == 0 ? s.T("bp.bypassedNothing") : s.T("bp.bypassedKept", ("what", s.List(on.Select(key => s.T(key)).ToArray())));
    }
}
