namespace BitSpring.Model;

/// <summary>
/// What the Enhancers panel offers and says, worked out the way Enhancers.svelte does it (and the
/// Apple app's Enhancers.swift): which choices there are, what the title-bar key and the footer
/// say, the notices of the core's own steps down, the other outputs to copy from. Pure: the
/// panel words it, the tests check it without a screen.
/// </summary>
public static class Enhancers
{
    /// <summary>"Upsample to" at most (kHz), the lowest first. The core takes the highest rate of the source's family that the DAC accepts up to it.</summary>
    public static readonly IReadOnlyList<double> UpsampleKhz = [192, 384, 768];

    /// <summary>The upsampling filters; null is the standard one (the core's own short filter).</summary>
    public static readonly IReadOnlyList<UpsampleFilter?> Filters = [null, UpsampleFilter.Linear, UpsampleFilter.Minimum, UpsampleFilter.Apodizing];

    /// <summary>The two lengths of the long filters, in taps.</summary>
    public static readonly IReadOnlyList<int> Taps = [65536, 1_048_576];

    /// <summary>Hz of transition band at each length, for a 44.1 kHz recording.</summary>
    public static double TransitionHz(int taps) => taps == 65536 ? 13 : 0.8;

    public static readonly IReadOnlyList<Crossfeed?> Crossfeeds = [null, Crossfeed.Light, Crossfeed.Medium, Crossfeed.Strong];

    public static readonly IReadOnlyList<LevelMode?> Levels = [null, LevelMode.Track, LevelMode.Album];

    /// <summary>DSD output: off, or encoded to this rate and sent as DoP. A computer offers them all; the output steps down by itself when the processor can't keep up.</summary>
    public static readonly IReadOnlyList<int?> DsdOut = [null, 64, 128, 256];

    /// <summary>The modulator orders, the better one first.</summary>
    public static readonly IReadOnlyList<int> DsdOrders = [7, 5];

    /// <summary>
    /// Each modulator's signal-to-noise at each DSD rate, dB: measured by the engine's tests (a
    /// 1 kHz tone at full scale against the noise from 20 Hz to 20 kHz), rounded down.
    /// </summary>
    public static int DsdSnr(int rate, int order) => (rate, order) switch
    {
        (64, 5) => 109,
        (64, _) => 119,
        (128, 5) => 127,
        (128, _) => 132,
        (_, 5) => 146,
        _ => 160,
    };

    /// <summary>
    /// The "upsample to" choices for <paramref name="device"/>, off first: those the DAC can reach
    /// in some family (192 needs 176.4 kHz or more, 384 needs 352.8, 768 needs 705.6), so no two
    /// choices end at the same rate. The lowest is always there (a DAC that tops out lower still
    /// upsamples to its highest), and so is the one <paramref name="chosen"/>, whatever the DAC; an
    /// output whose rates aren't known (none listed yet) gets them all.
    /// </summary>
    public static IReadOnlyList<double?> UpsampleChoices(Device? device, double? chosen)
    {
        double top = device is { Rates.Count: > 0 } d ? d.Rates.Max() : double.MaxValue;
        var choices = new List<double?> { null };
        foreach (double khz in UpsampleKhz)
        {
            // (The 44.1 kHz family's rate under it: 176.4 for 192.)
            bool reached = top >= Math.Floor(khz * 1000 * 44100 / 48000);
            if (khz == UpsampleKhz[0] || reached || khz == chosen)
            {
                choices.Add(khz);
            }
        }
        return choices;
    }

    /// <summary>The filter block shows while it has something to filter: upsampling, or DSD output (which upsamples to its own rate through the same filter).</summary>
    public static bool ShowsFilter(DspSettings settings) => settings.UpsampleKhz is not null || settings.DsdOut is not null;

    /// <summary>The filter's length is chosen for the linear and minimum-phase filters (a computer's choice: a phone plays the shorter only).</summary>
    public static bool HasLength(DspSettings settings) => settings.UpsampleFilter is UpsampleFilter.Linear or UpsampleFilter.Minimum;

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
        s.List(TriggerStateKeys(settings, eqName).Select(key => s.T(key)).ToArray());

    /// <summary>The panel's last line: <c>enh.footerOn</c> naming what breaks bit-perfect, else bit-perfect with or without the lossy corrections.</summary>
    public static string FooterKey(DspSettings settings, string? eqName) =>
        ActiveProcessing(settings, eqName).Count > 0 ? "enh.footerOn" : LossyOn(settings) ? "enh.footerLossy" : "enh.footerPure";

    public static string Footer(Strings s, DspSettings settings, string? eqName) =>
        s.T(FooterKey(settings, eqName), ("what", s.List(ActiveProcessing(settings, eqName).Select(key => s.T(key)).ToArray())));

    /// <summary>
    /// The processing's cost in percent of one core, where it is worth showing: a long filter or
    /// DSD output playing, and the core has measured it. Null otherwise.
    /// </summary>
    public static double? LoadPercent(Signal? signal, double? load) =>
        (signal?.UpsampleFilter is not null || signal?.DsdOut is not null) && load is double l && l != 0 ? l * 100 : null;

    /// <summary>"Processor load: 34% of one core": one decimal below 10 %, none above.</summary>
    public static string LoadText(Strings s, double pct) => s.T("enh.load", ("pct", s.Num(pct, pct < 10 ? 1 : 0)));

    /// <summary>
    /// Why the filter changed by itself, while the filter it left on is still the one chosen; null
    /// otherwise. A length written with an abbreviation's dot ("64 тыс.") ends the sentence with
    /// that dot, not a second one.
    /// </summary>
    public static string? FilterNotice(Strings s, FilterStepped? stepped, DspSettings settings)
    {
        if (stepped is null || stepped.Filter != settings.UpsampleFilter)
        {
            return null;
        }
        if (stepped.Filter is null || stepped.Taps is not int taps)
        {
            return s.T("enh.stepStandard");
        }
        string length = s.T($"enh.len.{taps}");
        string text = s.T("enh.stepShorter", ("length", length));
        return length.EndsWith('.') ? text.Replace($"{length}.", length, StringComparison.Ordinal) : text;
    }

    /// <summary>
    /// The one notice under DSD output: why it changed by itself, why it doesn't run, or that it
    /// runs at a lower rate than chosen; null when there is nothing to say.
    /// </summary>
    public static string? DsdNotice(Strings s, DsdStepped? stepped, DspSettings settings, Signal? signal)
    {
        if (stepped is { } step && step.DsdOut == settings.DsdOut && (step.Order is null || step.Order == settings.DsdOrder))
        {
            return step.Kind switch
            {
                "off" => s.T("enh.dsdStepOff"),
                "order" => s.T("enh.dsdStepOrder"),
                _ => s.T("enh.dsdStepRate", ("dsd", $"DSD{step.DsdOut}")),
            };
        }
        if (signal is not null && settings.DsdOut is not null && signal.DsdOut is null && signal.DsdOutNote is { } note)
        {
            return s.T("enh.dsdOff", ("reason", s.DsdOutNoteText(note)));
        }
        if (signal?.DsdOut is int played && settings.DsdOut is int chosen && played < chosen)
        {
            return s.T("enh.dsdLimited", ("dsd", $"DSD{played}"));
        }
        return null;
    }

    /// <summary>
    /// The name to show for an output that has settings: as last seen. One kept by an earlier
    /// version, which kept no names, has its key for a name: null (the caller says
    /// <c>enh.earlierOutput</c>). (On Windows the key is the endpoint's id, which names nothing.)
    /// </summary>
    public static string? StoredOutputName(string key, string? name) => string.IsNullOrEmpty(name) || name == key ? null : name;

    /// <summary>The other outputs with settings of their own, to copy from, by name in the UI language's order (<c>dspOthers</c>).</summary>
    public static IReadOnlyList<DspSource> OtherOutputs(IReadOnlyDictionary<string, DspEntry> byDevice, string selectedKey, Strings s)
    {
        string earlier = s.T("enh.earlierOutput");
        var order = TextOrder.Of(s);
        return
        [
            .. byDevice.Where(e => e.Key != selectedKey)
                .Select(e => StoredOutputName(e.Key, e.Value.Name) is { } name ? new DspSource(e.Key, s.DeviceLabel(name)) : new DspSource(e.Key, earlier))
                .Order(Comparer<DspSource>.Create((a, b) => order.Compare(a.Name, b.Name))),
        ];
    }

    /// <summary>
    /// The lines under volume levelling while it is on: how much of the library is measured ("Library
    /// measured: 812 of 1,026", or the run with Stop), the tags being written or written, and the
    /// offer to write them. None while the library is empty or the core hasn't said.
    /// </summary>
    public static IReadOnlyList<LevellingLine> LevellingLines(Strings s, LoudnessStatus? l)
    {
        if (l is null || l.Tracks == 0)
        {
            return [];
        }
        var lines = new List<LevellingLine>();
        if (l.Running is [int done, int total])
        {
            lines.Add(new LevellingLine(s.T("enh.levelRunning", ("done", s.Num(done)), ("total", s.Num(total))), Fraction(done, total), LevellingAction.StopMeasuring, s.T("enh.levelStop")));
        }
        else
        {
            bool more = l.Analysed < l.Tracks;
            lines.Add(new LevellingLine(s.T("enh.levelStatus", ("done", s.Num(l.Analysed)), ("total", s.Num(l.Tracks))), null, more ? LevellingAction.Measure : LevellingAction.None, more ? s.T("enh.levelAnalyze") : null));
        }
        if (l.Tagging is [int written, int all])
        {
            lines.Add(new LevellingLine(s.T("enh.tagsRunning", ("done", s.Num(written)), ("total", s.Num(all))), Fraction(written, all), LevellingAction.StopTags, s.T("enh.levelStop")));
            return lines;
        }
        if (l.Tagged is [int ok, int failed])
        {
            lines.Add(new LevellingLine(s.Sentences(s.T("enh.tagsDone", ("written", s.Num(ok))), failed > 0 ? s.T("enh.tagsFailed", ("failed", s.Num(failed))) : null), null, LevellingAction.None, null));
        }
        if (l.Untagged > 0 && l.Running is null)
        {
            lines.Add(new LevellingLine(s.T("enh.tagsOffer", ("count", s.Num(l.Untagged))), null, LevellingAction.WriteTags, s.T("enh.tagsWrite")));
        }
        return lines;
    }

    private static double Fraction(int done, int total) => total > 0 ? Math.Clamp((double)done / total, 0, 1) : 0;
}

/// <summary>An output to copy processing from: its settings key and its name as shown.</summary>
public sealed record DspSource(string Key, string Name);

/// <summary>What a line under volume levelling offers to do.</summary>
public enum LevellingAction
{
    None,
    /// <summary>Measure the library's tracks not measured yet (<c>loudness_analyze</c>, start).</summary>
    Measure,
    StopMeasuring,
    /// <summary>Write the measured loudness into the files' tags: asked about first.</summary>
    WriteTags,
    StopTags,
}

/// <summary>A line under volume levelling: what stands (and how far a run is, 0 to 1), and what it offers to do, in words.</summary>
public sealed record LevellingLine(string Text, double? Progress, LevellingAction Action, string? ActionText)
{
    /// <summary>A run is under way (its bar shows), for the UI's bindings, which never pass a null on to a function.</summary>
    public bool HasProgress => Progress is not null;

    public double Fraction => Progress ?? 0;
}
