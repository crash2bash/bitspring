namespace BitSpring.Model;

// Outputs coming and going on a computer (Android's OutputPlug.kt and OutputsGone.kt, with a
// computer's own rules): the music moves to a DAC or headphones plugged in; what plays on an
// output that goes pauses rather than going on from the speakers, and the output is picked again
// once it is back. The Apple app's OutputPlug.swift is the same, rule for rule.

/// <summary>
/// What the core says when the system's outputs changed (the <c>outputs</c> event): the uids of
/// those plugged in or switched on; none when some only went, or came back after a moment.
/// </summary>
public sealed record OutputsChange
{
    public IReadOnlyList<string> Arrived { get; set; } = [];
}

public static class OutputPlug
{
    /// <summary>
    /// The output of those that <paramref name="arrived"/> which takes the sound from the one
    /// <paramref name="selected"/>, or null to stay there. DACs and headphones do; a display or
    /// a virtual device that turns up does not. A wire comes before Bluetooth: Bluetooth takes
    /// the sound only from the computer's own outputs (Windows doesn't say which of them are
    /// speakers), or from other Bluetooth. Nor does anything take it from a network player or a
    /// virtual device, which are set up on purpose.
    /// </summary>
    public static Device? Plugged(IReadOnlyList<string> arrived, IReadOnlyList<Device> devices, string selected)
    {
        if (devices.FirstOrDefault(d => d.Uid == selected) is not { Network: false } current || current.Transport is "AirPlay" or "Aggregate" or "Virtual")
        {
            return null;
        }
        int? Rank(Device d) => d.Transport switch
        {
            "Usb" or "Thunderbolt" => 0,
            "BuiltIn" => 1,
            "Bluetooth" when current.Transport is "BuiltIn" or "Bluetooth" => 2,
            _ => null,
        };
        return devices
            .Where(d => arrived.Contains(d.Uid) && d.Uid != selected && !d.Network && !IsVoiceOnly(d) && Rank(d) is not null)
            .OrderBy(d => Rank(d))
            // (One device may bring several outputs: the system's own choice among them.)
            .ThenByDescending(d => d.IsDefault)
            .FirstOrDefault();
    }

    /// <summary>
    /// "Play when headphones are connected" is meant for <paramref name="d"/>: headphones or a
    /// DAC (Windows doesn't tell the headphone jack from the speakers). Not a display that is back.
    /// </summary>
    public static bool PlaysWhenPlugged(Device d) =>
        !d.Network && !IsVoiceOnly(d) && d.Transport is "Usb" or "Thunderbolt" or "Bluetooth" or "BuiltIn";

    /// <summary>
    /// The output left behind, back as <paramref name="d"/>: picked again? Null: not yet (a headset
    /// in a call). Not when Bluetooth would take music that <paramref name="plays"/> by now over
    /// a wire (<paramref name="current"/>).
    /// </summary>
    public static bool? ComesBack(Device d, Device? current, bool plays) =>
        IsVoiceOnly(d) ? null
        : d.Transport != "Bluetooth" || !plays || current is null || current.Transport is "BuiltIn" or "Bluetooth";

    /// <summary>
    /// The output picked, listed <paramref name="before"/> and not <paramref name="after"/>: it
    /// went. Not a network player, which comes and goes from the list.
    /// </summary>
    public static bool Gone(IReadOnlyList<Device> before, IReadOnlyList<Device> after, string selected) =>
        before.Any(d => d.Uid == selected && !d.Network) && !after.Any(d => d.Uid == selected);

    /// <summary>A headset's voice channel (Bluetooth's 8 to 24 kHz) is no output for music.</summary>
    private static bool IsVoiceOnly(Device d) => d.NominalRate is > 0 and < 32_000;
}
