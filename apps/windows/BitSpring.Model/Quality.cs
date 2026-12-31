namespace BitSpring.Model;

// The quality check and the rip check as the commands answer them (api.ts's QualityReport and
// RipResult; the engine's quality.rs and ripcheck.rs), and the pure parts of quality.ts,
// QualityDialog.svelte's chart and Library.svelte's album page that decide what is said. The
// Apple app's Quality.swift is the twin.

/// <summary>What the check concludes (the engine's <c>Verdict</c>): its kind, and for "padded" the bits the file really holds.</summary>
public sealed record QualityVerdict
{
    /// <summary>"genuine" | "upsampled" | "fromLossy" | "padded" | "lossy" | "dsd" | "inconclusive"</summary>
    public string Kind { get; set; } = "inconclusive";
    public int? Bits { get; set; }
}

/// <summary>What the quality check found in one file (<c>quality_check</c>, <c>quality_cached</c>).</summary>
public sealed record QualityReport
{
    public QualityVerdict Verdict { get; set; } = new();
    public int SampleRate { get; set; }
    /// <summary>Bit depth the file declares, and the one its samples use (24-bit files only).</summary>
    public int? Bits { get; set; }
    public int? EffectiveBits { get; set; }
    /// <summary>Where the music ends, Hz; null: it reaches the top of the file's range.</summary>
    public double? CutoffHz { get; set; }
    /// <summary>The music stops at a wall there (rather than fading out).</summary>
    public bool Wall { get; set; }
    /// <summary>The average spectrum in dB, evenly from 0 Hz to half the sample rate.</summary>
    public IReadOnlyList<double> Spectrum { get; set; } = [];
    public double PeakDb { get; set; }
    /// <summary>Places where the signal stays at full scale for 3 samples or more.</summary>
    public int Clipped { get; set; }
    /// <summary>Seconds of audio that went into the spectrum (silence left out).</summary>
    public double AnalysedSecs { get; set; }
}

/// <summary>What checking a CD rip against other people's rips of the disc came to (<c>rip_check</c>, <c>rip_cached</c>).</summary>
public sealed record RipResult
{
    /// <summary>"checked" | "unfit" (not a CD rip that could be checked)</summary>
    public string Kind { get; set; } = "checked";
    /// <summary>checked: "verified" | "partly" | "different" | "unknown"</summary>
    public string? Status { get; set; }
    /// <summary>Rips in the database with this very audio.</summary>
    public int Matching { get; set; }
    /// <summary>Rips of this disc in the database, whatever their audio.</summary>
    public int Known { get; set; }
    /// <summary>The shift in samples at which it matched (another pressing when not 0).</summary>
    public long Offset { get; set; }
    /// <summary>When partly: per track, the same as in the database (null: can't tell).</summary>
    public IReadOnlyList<bool?> Tracks { get; set; } = [];
    /// <summary>When, in Unix seconds.</summary>
    public long CheckedAt { get; set; }
    /// <summary>unfit: "format" | "frames" | "length"</summary>
    public string? Why { get; set; }
}

/// <summary>How a verdict's badge looks in a track row: suspect in alarm, genuine as a tick, the rest quiet.</summary>
public enum BadgeTone
{
    /// <summary>Not checked: no badge.</summary>
    None,
    Suspect,
    Ok,
    Open,
}

/// <summary>
/// How the dialog's verdict bar is coloured. QualityDialog.svelte gives the suspect verdicts the
/// alarm border and "can't tell" a muted one; the rest are plain. On Windows: an InfoBar's severity.
/// </summary>
public enum VerdictSeverity
{
    Success,
    Warning,
    Informational,
}

/// <summary>A sentence to say: its key and its figures in kHz.</summary>
public sealed record VerdictWords(string Key, IReadOnlyDictionary<string, double> Khz);

public static class Quality
{
    /// <summary>Verdicts that say the file is less than it claims (quality.ts's <c>SUSPECT</c>).</summary>
    public static readonly IReadOnlySet<string> Suspect = new HashSet<string> { "upsampled", "fromLossy", "padded" };

    public static readonly double CdHz = 22_050;

    public static BadgeTone ToneOf(string kind) =>
        Suspect.Contains(kind) ? BadgeTone.Suspect : kind == "genuine" ? BadgeTone.Ok : BadgeTone.Open;

    /// <summary>The verdict bar: genuine is a pass, a suspect verdict a warning, the rest (lossy, DSD, can't tell) information.</summary>
    public static VerdictSeverity SeverityOf(string kind) =>
        Suspect.Contains(kind) ? VerdictSeverity.Warning : kind == "genuine" ? VerdictSeverity.Success : VerdictSeverity.Informational;

    /// <summary>One or two sentences on what the check found (quality.ts's <c>verdictDetail</c>).</summary>
    public static VerdictWords Detail(QualityReport r)
    {
        var cut = r.CutoffHz is double c ? new Dictionary<string, double> { ["khz"] = c / 1000 } : [];
        switch (r.Verdict.Kind)
        {
            case "genuine":
                return r.CutoffHz is double hz ? new(hz > 22_500 ? "q.d.genuineHigh" : "q.d.genuineFade", cut) : new("q.d.genuineFull", cut);
            case "upsampled":
                // No wall: what gave it away is the music's mirror image above the old file's limit.
                if (!r.Wall && r.CutoffHz is double mirror)
                {
                    return new("q.d.mirror", new Dictionary<string, double> { ["khz"] = mirror / 1000, ["rate"] = r.SampleRate / 1000.0, ["from"] = mirror * 2 / 1000 });
                }
                cut["rate"] = r.SampleRate / 1000.0;
                return new("q.d.upsampled", cut);
            case "fromLossy":
                return new("q.d.fromLossy", cut);
            case "padded":
                return new("q.d.padded", cut);
            case "lossy":
                return new("q.d.lossy", cut);
            case "dsd":
                return new("q.d.dsd", cut);
            default:
                return r.AnalysedSecs < 3 ? new("q.d.short", cut) : new(r.Wall ? "q.d.wallAmbiguous" : "q.d.gradualLow", cut);
        }
    }

    /// <summary>The album's verdicts, most common first, with their counts (equal counts keep the order they were first met in).</summary>
    public static IReadOnlyList<(string Kind, int Count)> Counts(IEnumerable<QualityReport> reports)
    {
        var order = new List<string>();
        var counts = new Dictionary<string, int>();
        foreach (var r in reports)
        {
            if (!counts.ContainsKey(r.Verdict.Kind))
            {
                order.Add(r.Verdict.Kind);
            }
            counts[r.Verdict.Kind] = counts.GetValueOrDefault(r.Verdict.Kind) + 1;
        }
        return [.. order.Select((k, i) => (k, i)).OrderByDescending(x => counts[x.k]).ThenBy(x => x.i).Select(x => (x.k, counts[x.k]))];
    }

    /// <summary>Every track of the album checked and measured: "Check quality" isn't offered any more.</summary>
    public static bool AlbumChecked(IReadOnlyList<string> paths, IReadOnlyDictionary<string, QualityReport> quality, IReadOnlyDictionary<string, Dynamics> dynamics) =>
        paths.Count > 0 && paths.All(p => quality.ContainsKey(p) && dynamics.ContainsKey(p));

    // MARK: The rip check

    /// <summary>
    /// What a CD holds: 16 bits, 44.1 kHz, stereo, and not a lossy copy of it (Library.svelte's
    /// <c>ripFit</c>): the albums the rip check is offered for.
    /// </summary>
    public static bool RipFit(IReadOnlyList<LibTrack> tracks) =>
        tracks.Count > 0 && tracks.All(t => t is { Lossless: true, Bits: 16, SampleRate: 44_100, Channels: 2 });

    /// <summary>"Verify the rip" is offered: nothing known yet, or the database didn't have the disc (and may by now).</summary>
    public static bool RipOffer(bool fit, RipResult? rip) => fit && rip is null or { Kind: "checked", Status: "unknown" };

    /// <summary>The database's rips disagree with track <paramref name="i"/> (its badge).</summary>
    public static bool RipMiss(RipResult? rip, int i) =>
        rip is { Kind: "checked", Status: "partly" } && i >= 0 && i < rip.Tracks.Count && rip.Tracks[i] == false;

    /// <summary>The answer says something is wrong with the rip (its line warns).</summary>
    public static bool RipBad(RipResult? rip) => rip is { Kind: "checked", Status: "partly" or "different" };

    /// <summary>The track numbers (else places, counted from 1) of the tracks that differ.</summary>
    public static IReadOnlyList<int> RipBadTracks(RipResult rip, IReadOnlyList<int?> numbers) =>
        [.. rip.Tracks.Select((same, i) => (same, i)).Where(t => t.same == false).Select(t => (t.i < numbers.Count ? numbers[t.i] : null) ?? t.i + 1)];

    extension(Strings s)
    {
        /// <summary>The rip check's verdict in a sentence, to follow "Rip:" (Library.svelte's <c>ripText</c>). <paramref name="numbers"/>: the album's track numbers, in disc order.</summary>
        public string RipText(RipResult rip, IReadOnlyList<int?> numbers)
        {
            if (rip.Kind == "unfit")
            {
                return s.T($"rip.unfit.{rip.Why ?? "format"}");
            }
            switch (rip.Status)
            {
                case "verified":
                    return s.Sentences(s.Tn("rip.verified", rip.Matching), rip.Offset != 0 ? s.T("rip.pressing", ("n", s.Num(Math.Abs(rip.Offset), 0))) : null);
                case "partly":
                    var bad = RipBadTracks(rip, numbers);
                    return s.Tn("rip.partly", bad.Count, ("tracks", s.List([.. bad.Select(n => s.Num(n))])));
                case "different":
                    return s.Tn("rip.different", rip.Known);
                default:
                    return s.T("rip.unknown");
            }
        }

        public string VerdictLabel(string kind) => s.T($"q.v.{kind}");

        /// <summary>The sentence <see cref="Detail"/> picked, its figures filled in.</summary>
        public string VerdictText(QualityReport r)
        {
            var w = Detail(r);
            return s.T(w.Key, [.. w.Khz.Select(k => (k.Key, (string?)s.Num(k.Value, 1)))]);
        }

        /// <summary>"Upsampled (11), Looks genuine (1)": counts only when there is more than one kind.</summary>
        public string QualitySummary(IEnumerable<QualityReport> reports)
        {
            var counts = Counts(reports);
            return s.List(counts.Select(c => counts.Count > 1 ? $"{s.VerdictLabel(c.Kind)} ({s.Num(c.Count)})" : s.VerdictLabel(c.Kind)).ToArray());
        }

        /// <summary>A number with at most <paramref name="digits"/> significant digits ("4.7", "0.39", "12"): the web's <c>maximumSignificantDigits</c>.</summary>
        public string Significant(double n, int digits)
        {
            if (n == 0 || !double.IsFinite(n))
            {
                return s.Num(0);
            }
            int magnitude = (int)Math.Floor(Math.Log10(Math.Abs(n)));
            int decimals = Math.Max(0, digits - 1 - magnitude);
            double scale = Math.Pow(10, digits - 1 - magnitude);
            return s.Num(Math.Round(n * scale, MidpointRounding.AwayFromZero) / scale, decimals);
        }
    }
}

/// <summary>
/// QualityDialog.svelte's chart for a chart <c>width</c> wide: its height, the plot's place, 120 dB
/// under the loudest point on 10 dB lines, the ticks, the CD's limit where the file claims to go
/// beyond it, and the cutoff where the music stops at a wall or an upsampled file's mirror image begins.
/// </summary>
public sealed class SpectrumChart
{
    public const double PadL = 38, PadR = 10, PadT = 10, PadB = 24;

    public SpectrumChart(double width, QualityReport report)
    {
        Report = report;
        Width = Math.Max(280, width);
        Height = Math.Round(Math.Min(210, Math.Max(160, Width * 0.4)), MidpointRounding.AwayFromZero);
        Nyquist = report.SampleRate / 2.0;
        double max = report.Spectrum.Count > 0 ? report.Spectrum.Max() : -200;
        Top = Math.Ceiling(Math.Max(-200, max) / 10) * 10;
    }

    public QualityReport Report { get; }
    public double Width { get; }
    public double Height { get; }
    public double Nyquist { get; }
    public double Top { get; }
    public double Bottom => Top - 120;
    public double PlotWidth => Width - PadL - PadR;
    public double PlotHeight => Height - PadT - PadB;

    public double X(double hz) => PadL + hz / Nyquist * PlotWidth;

    public double Y(double db) => PadT + (Top - Math.Max(Bottom, Math.Min(Top, db))) / (Top - Bottom) * PlotHeight;

    /// <summary>The trace: each band at its middle.</summary>
    public IReadOnlyList<(double X, double Y)> Points
    {
        get
        {
            double n = Report.Spectrum.Count;
            return [.. Report.Spectrum.Select((d, i) => (X((i + 0.5) / n * Nyquist), Y(d)))];
        }
    }

    /// <summary>About one label per 60 points.</summary>
    public double XStep => new[] { 2_000.0, 5_000, 10_000, 20_000, 50_000 }.FirstOrDefault(step => Nyquist / step * 60 <= PlotWidth, 50_000);

    public IReadOnlyList<double> XTicks => [.. Enumerable.Range(0, (int)Math.Floor(Nyquist / XStep) + 1).Select(i => i * XStep)];

    public IReadOnlyList<double> YTicks => [.. Enumerable.Range(0, 5).Select(i => Top - i * 30)];

    public bool IsSuspect => Quality.Suspect.Contains(Report.Verdict.Kind);

    public bool ShowsCd => Nyquist > 24_000;

    public double? Cutoff => Report.CutoffHz is double hz && (Report.Wall || Report.Verdict.Kind == "upsampled") ? hz : null;
}
