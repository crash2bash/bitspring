using System.Text.Json.Serialization;

namespace BitSpring.Model;

// The blind test (ABX): what the commands answer (api.ts's AbxPrepared, AbxResult; the engine's
// abx.rs), what is asked for (abx.svelte.ts), and the pure parts of AbxDialog.svelte: the dialog's
// state as the answers come in, and the notes on what was done to make the two comparable. The
// Apple app's Abx.swift is the twin.

/// <summary>A long filter a side was upsampled with (filter against filter).</summary>
public sealed record AbxFilter
{
    public string Kind { get; set; } = "linear";
    public int Taps { get; set; }
}

/// <summary>One side of a blind test, as it was found and as it plays.</summary>
public sealed record AbxSide
{
    public int Rate { get; set; }
    public int? Bits { get; set; }
    /// <summary>Brought to the other one's sample rate for the test.</summary>
    public bool Resampled { get; set; }
    /// <summary>Turned down by this much to match the other (0 or negative), dB.</summary>
    public double GainDb { get; set; }
    public AbxFilter? Filter { get; set; }
}

/// <summary>What was done to make the two comparable.</summary>
public sealed record AbxPrepared
{
    /// <summary>The rate both play at.</summary>
    public int Rate { get; set; }
    public AbxSide A { get; set; } = new();
    public AbxSide B { get; set; } = new();
    /// <summary>How much later B's music started than A's (ms, negative: earlier); already cut away.</summary>
    public double OffsetMs { get; set; }
    /// <summary>1: the same waveform; near 0: different music.</summary>
    public double Likeness { get; set; } = 1;
    public double Seconds { get; set; }
    /// <summary>The music is longer than what is compared.</summary>
    public bool Shortened { get; set; }
    /// <summary>Sample for sample the same: nothing to hear.</summary>
    public bool Identical { get; set; }
}

/// <summary>One answered trial, told only when the test is over.</summary>
public sealed record AbxTrial
{
    public bool XIsA { get; set; }
    public bool SaidA { get; set; }

    [JsonIgnore]
    public bool Right => XIsA == SaidA;
}

public sealed record AbxResult
{
    public int Correct { get; set; }
    public int Total { get; set; }
    /// <summary>The chance of doing at least this well by guessing.</summary>
    public double P { get; set; } = 1;
    public IReadOnlyList<AbxTrial> Trials { get; set; } = [];

    /// <summary>By convention: below one chance in twenty, a difference is very likely heard.</summary>
    [JsonIgnore]
    public bool Heard => P < 0.05;
}

/// <summary><c>abx_start</c>'s answer.</summary>
public sealed record AbxInfo
{
    public AbxPrepared Prepared { get; set; } = new();
    public int Trials { get; set; } = 16;
}

/// <summary><c>abx_answer</c>'s answer: how many trials are done, and the result with the last one.</summary>
public sealed record AbxProgress
{
    public int Done { get; set; }
    public int Total { get; set; }
    public AbxResult? Result { get; set; }
}

/// <summary>The three keys of the test.</summary>
public enum AbxWhich
{
    A,
    B,
    X,
}

/// <summary>What a blind test compares.</summary>
public enum AbxKind
{
    /// <summary>Two files of the same music (from the quality dialog).</summary>
    Files,
    /// <summary>The file as it is (A) against it through the processing that is on (B).</summary>
    Processing,
    /// <summary>The playing track upsampled to the DAC's rate with the standard filter (A) and with the long filter playing it (B).</summary>
    Filters,
}

/// <summary>A blind test asked for (abx.svelte.ts's <c>AbxRequest</c>): what is compared, on which file.</summary>
public sealed record AbxRequest(AbxKind Kind, string A, string Title, string? B = null, string? AName = null, string? BName = null);

/// <summary>What a blind test interrupted: it plays on from there when the test is closed (+page.svelte's <c>interrupted</c>).</summary>
public sealed record Interrupted(string Path, int Index, double Position, bool Paused);

/// <summary>A note on what was done to make the two comparable: its key and its figures (<see cref="Time"/>: a length in seconds).</summary>
public sealed record AbxNote(string Key, IReadOnlyDictionary<string, double>? Numbers = null, IReadOnlyDictionary<string, string>? Texts = null, AbxFilter? Filter = null, double? Time = null);

/// <summary>
/// The dialog's state (AbxDialog.svelte's <c>$state</c>s), changed only by the steps below: the two
/// prepared, a key pressed, an answer, "Test again", a new trial count, a failure.
/// </summary>
public sealed record AbxView
{
    public AbxPrepared? Prepared { get; init; }
    public EngineError? Error { get; init; }
    public int Total { get; init; } = 16;
    public int Done { get; init; }
    public AbxResult? Result { get; init; }
    public AbxWhich Listening { get; init; } = AbxWhich.A;
    public bool Paused { get; init; }
    /// <summary>A switch or an answer is on its way to the player.</summary>
    public bool Busy { get; init; }

    /// <summary>The two are prepared and differ: the keys work.</summary>
    public bool Ready => Prepared is { Identical: false } && Error is null;

    /// <summary>The trial count can change only before the first answer.</summary>
    public bool ChoosesTrials => Done == 0 && Result is null;

    public AbxView PreparedWith(AbxInfo info) => this with { Prepared = info.Prepared, Total = info.Trials };

    public AbxView Failed(EngineError e) => this with { Error = e, Busy = false };

    /// <summary>A key pressed: null when it does nothing now.</summary>
    public AbxView? Listen(AbxWhich which) => Ready && !Busy ? this with { Listening = which, Busy = true } : null;

    public AbxView Listened() => this with { Paused = false, Busy = false };

    /// <summary>An answer given: null when it does nothing now (not ready, busy, or the test is over).</summary>
    public AbxView? Answer() => Ready && !Busy && Result is null ? this with { Busy = true } : null;

    public AbxView Answered(AbxProgress p) => this with { Done = p.Done, Result = p.Result, Busy = false };

    public AbxView Again() => this with { Result = null, Done = 0, Listening = AbxWhich.A };
}

public static class Abx
{
    /// <summary>The trial counts offered before the first answer.</summary>
    public static readonly IReadOnlyList<int> TrialCounts = [8, 12, 16, 24];

    public static string Name(this AbxWhich which) => which switch
    {
        AbxWhich.B => "b",
        AbxWhich.X => "x",
        _ => "a",
    };

    public static string Letter(this AbxWhich which) => which.Name().ToUpperInvariant();

    public static string Name(this AbxKind kind) => kind switch
    {
        AbxKind.Files => "files",
        AbxKind.Filters => "filters",
        _ => "processing",
    };

    /// <summary>
    /// The chance of getting at least <paramref name="correct"/> of <paramref name="total"/> right
    /// by guessing (each trial a coin toss): the engine's <c>p_value</c>, the binomial tail.
    /// </summary>
    public static double PValue(int correct, int total)
    {
        if (total <= 0)
        {
            return 1;
        }
        int k0 = Math.Clamp(correct, 0, total);
        double term = Math.Pow(0.5, total);
        double sum = k0 == 0 ? term : 0;
        for (int k = 1; k <= total; k++)
        {
            term *= (double)(total - k + 1) / k;
            if (k >= k0)
            {
                sum += term;
            }
        }
        return Math.Min(1, sum);
    }

    /// <summary>Only files can be tested: not a streaming track (Enhancers.svelte's checks), nor one on the network (a media server's, a share's).</summary>
    public static bool IsFile(string? path) =>
        !string.IsNullOrEmpty(path) && !path.StartsWith("qobuz:", StringComparison.Ordinal) && !path.StartsWith("tidal:", StringComparison.Ordinal) && !Network.IsNetworkPath(path);

    /// <summary>"Blind test: do I hear it?" is offered: a file plays, and processing that reshapes the sound is on (an equalizer, convolution, crossfeed).</summary>
    public static bool CanTestProcessing(string? path, string? eqName, DspSettings settings) =>
        IsFile(path) && (eqName is not null || settings.Convolution is not null || settings.Crossfeed is not null);

    /// <summary>"Compare with the standard filter, blind": a long filter plays this track, and no DSD output runs.</summary>
    public static bool CanTestFilter(string? path, Signal? signal) =>
        IsFile(path) && signal?.UpsampleFilter is not null && signal.DsdOut is null;

    /// <summary>Whether to play <paramref name="was"/> again once the test is closed: it was there, the queue still holds its track at its place, and nothing else has started meanwhile.</summary>
    public static bool ResumeAfter(Interrupted? was, IReadOnlyList<string> queue, bool active) =>
        was is not null && was.Index >= 0 && was.Index < queue.Count && queue[was.Index] == was.Path && !active;

    /// <summary>The notes in the order they matter to a listener (AbxDialog.svelte's <c>notes</c>).</summary>
    public static IReadOnlyList<AbxNote> Notes(AbxKind kind, AbxPrepared p)
    {
        var output = new List<AbxNote>();
        if (kind == AbxKind.Filters)
        {
            // The same track at the same rate, lined up and equally loud by construction: what
            // differs is the filter, and any gain is the same on both.
            output.Add(new("abx.n.filters", new Dictionary<string, double> { ["from"] = p.A.Rate / 1000.0, ["to"] = p.Rate / 1000.0 }, Filter: p.B.Filter));
            if (p.A.GainDb < -0.01)
            {
                output.Add(new("abx.n.filtersGain", new Dictionary<string, double> { ["db"] = -p.A.GainDb }));
            }
            if (p.Shortened)
            {
                output.Add(new("abx.n.short", Time: p.Seconds));
            }
            output.Add(new("abx.n.fade"));
            return output;
        }
        if (kind == AbxKind.Processing)
        {
            output.Add(new("abx.n.processing"));
        }
        if (p.A.Resampled || p.B.Resampled)
        {
            var side = p.A.Resampled ? p.A : p.B;
            output.Add(new("abx.n.rate", new Dictionary<string, double> { ["rate"] = p.Rate / 1000.0, ["from"] = side.Rate / 1000.0 }, new Dictionary<string, string> { ["which"] = p.A.Resampled ? "A" : "B" }));
        }
        if (kind == AbxKind.Processing)
        {
            output.Add(p.A.GainDb < -0.01 ? new("abx.n.both", new Dictionary<string, double> { ["db"] = -p.A.GainDb }) : new("abx.n.matched"));
        }
        else
        {
            if (p.A.GainDb < -0.01)
            {
                output.Add(new("abx.n.gain", new Dictionary<string, double> { ["db"] = -p.A.GainDb }, new Dictionary<string, string> { ["which"] = "A" }));
            }
            else if (p.B.GainDb < -0.01)
            {
                output.Add(new("abx.n.gain", new Dictionary<string, double> { ["db"] = -p.B.GainDb }, new Dictionary<string, string> { ["which"] = "B" }));
            }
            else
            {
                output.Add(new("abx.n.level"));
            }
            if (Math.Abs(p.OffsetMs) >= 1)
            {
                output.Add(new("abx.n.offset", new Dictionary<string, double> { ["ms"] = Math.Round(Math.Abs(p.OffsetMs), MidpointRounding.AwayFromZero) }, new Dictionary<string, string> { ["which"] = p.OffsetMs > 0 ? "B" : "A" }));
            }
        }
        if (p.Shortened)
        {
            output.Add(new("abx.n.short", Time: p.Seconds));
        }
        output.Add(new("abx.n.fade"));
        return output;
    }

    extension(Strings s)
    {
        /// <summary>A side's filter by its names in the processing panel: "Linear phase, 1M"; the standard one for none.</summary>
        public string AbxFilterName(AbxFilter? f)
        {
            if (f is null)
            {
                return s.T("enh.filter.standard");
            }
            string name = s.T($"enh.filter.{f.Kind}");
            if (f.Kind == "apodizing")
            {
                return name;
            }
            string length = f.Taps is 65536 or 1_048_576 ? s.T($"enh.len.{f.Taps}") : s.Num(f.Taps);
            return $"{name}{s.T("list.sep")}{length}";
        }

        /// <summary>A note in words. (A name that ends with an abbreviation's dot, "1 Mio.", ends the sentence with that dot, not a second one.)</summary>
        public string AbxNoteText(AbxNote n)
        {
            var values = new List<(string, string?)>();
            foreach (var (k, v) in n.Texts ?? new Dictionary<string, string>())
            {
                values.Add((k, v));
            }
            foreach (var (k, v) in n.Numbers ?? new Dictionary<string, double>())
            {
                values.Add((k, s.Num(v, k == "ms" ? 0 : 1)));
            }
            if (n.Time is double time)
            {
                values.Add(("time", Format.Clock(time)));
            }
            if (n.Key != "abx.n.filters")
            {
                return s.T(n.Key, [.. values]);
            }
            string filter = s.AbxFilterName(n.Filter);
            values.Add(("filter", filter));
            string text = s.T(n.Key, [.. values]);
            return filter.EndsWith('.') ? text.Replace(filter + ".", filter, StringComparison.Ordinal) : text;
        }

        /// <summary>The chance of guessing this well, in percent at two significant digits.</summary>
        public string AbxChance(double p) => s.T("abx.chance", ("percent", s.Significant(p * 100, 2)));
    }
}
