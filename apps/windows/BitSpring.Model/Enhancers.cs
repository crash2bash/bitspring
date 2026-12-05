namespace BitSpring.Model;

/// <summary>
/// What the title bar's Enhancers key says of the processing, worked out the way
/// Enhancers.svelte does it (and the Apple app's Enhancers.swift). The panel itself comes with
/// stage 5.
/// </summary>
public static class Enhancers
{
    /// <summary>
    /// What breaks bit-perfect, as <c>enh.on.*</c> keys, in the header's order. The two lossy
    /// switches and the peak headroom aren't here: they don't change a lossless file.
    /// </summary>
    public static IReadOnlyList<string> ActiveProcessing(DspSettings settings, string? eqName)
    {
        var on = new List<string>();
        if (settings.UpsampleKhz is not null) on.Add("enh.on.upsampling");
        if (settings.DsdOut is not null) on.Add("enh.on.dsd");
        if (eqName is not null) on.Add("enh.on.eq");
        if (settings.Convolution is not null) on.Add("enh.on.convolution");
        if (settings.Crossfeed is not null) on.Add("enh.on.crossfeed");
        if (settings.Level is not null) on.Add("enh.on.level");
        return on;
    }

    /// <summary>Something acts on lossy files only.</summary>
    public static bool LossyOn(DspSettings settings) => settings.Headroom || settings.RestoreHighs;

    /// <summary>
    /// The key's state: what is on, else whether the lossy corrections are (<c>enh.lossyOnly</c>)
    /// or nothing (<c>enh.off</c>).
    /// </summary>
    public static IReadOnlyList<string> TriggerStateKeys(DspSettings settings, string? eqName)
    {
        var on = ActiveProcessing(settings, eqName);
        return on.Count > 0 ? on : [LossyOn(settings) ? "enh.lossyOnly" : "enh.off"];
    }

    /// <summary>The key's state in words: "off", "upsampling, equalizer".</summary>
    public static string Summary(Strings s, DspSettings settings, string? eqName) =>
        s.List(TriggerStateKeys(settings, eqName).Select(key => s.T(key)));
}
