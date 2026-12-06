using System.Globalization;
using System.Text.RegularExpressions;

namespace BitSpring.Model;

// The equalizer's response, computed here so the curve follows a dragged band at frame rate:
// eqmath.ts (and the Apple app's EqMath.swift) in C#, which mirror crates/engine/src/dsp/eq.rs
// (RBJ cookbook biquads, Butterworth cascades for the passes, the curve's log-frequency
// interpolation, the automatic preamp, the balance). The tests check it against numbers the
// engine itself computed (apps/apple/.../Reference/eq-reference.json). Pure functions, any thread.

/// <summary>One second-order section, normalised (a0 = 1). First-order sections have b2 = a2 = 0.</summary>
public readonly record struct Biquad(double B0, double B1, double B2, double A1, double A2)
{
    private static Biquad Norm(double b0, double b1, double b2, double a0, double a1, double a2) =>
        new(b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0);

    /// <summary>The RBJ cookbook biquad of <paramref name="kind"/> at <paramref name="freq"/> (below Nyquist).</summary>
    public static Biquad Rbj(FilterKind kind, double freq, double gainDb, double q, double fs)
    {
        double a = Math.Pow(10, gainDb / 40);
        double w0 = 2 * Math.PI * freq / fs;
        double sn = Math.Sin(w0), cs = Math.Cos(w0);
        double alpha = sn / (2 * q);
        switch (kind)
        {
            case FilterKind.Peak:
                return Norm(1 + alpha * a, -2 * cs, 1 - alpha * a, 1 + alpha / a, -2 * cs, 1 - alpha / a);
            case FilterKind.LowShelf:
            {
                double s = 2 * Math.Sqrt(a) * alpha;
                return Norm(a * ((a + 1) - (a - 1) * cs + s), 2 * a * ((a - 1) - (a + 1) * cs), a * ((a + 1) - (a - 1) * cs - s), (a + 1) + (a - 1) * cs + s, -2 * ((a - 1) + (a + 1) * cs), (a + 1) + (a - 1) * cs - s);
            }
            case FilterKind.HighShelf:
            {
                double s = 2 * Math.Sqrt(a) * alpha;
                return Norm(a * ((a + 1) + (a - 1) * cs + s), -2 * a * ((a - 1) + (a + 1) * cs), a * ((a + 1) + (a - 1) * cs - s), (a + 1) - (a - 1) * cs + s, 2 * ((a - 1) - (a + 1) * cs), (a + 1) - (a - 1) * cs - s);
            }
            case FilterKind.LowPass:
                return Norm((1 - cs) / 2, 1 - cs, (1 - cs) / 2, 1 + alpha, -2 * cs, 1 - alpha);
            case FilterKind.HighPass:
                return Norm((1 + cs) / 2, -(1 + cs), (1 + cs) / 2, 1 + alpha, -2 * cs, 1 - alpha);
            case FilterKind.BandPass:
                return Norm(alpha, 0, -alpha, 1 + alpha, -2 * cs, 1 - alpha);
            case FilterKind.Notch:
                return Norm(1, -2 * cs, 1, 1 + alpha, -2 * cs, 1 - alpha);
            default:
                return Norm(1 - alpha, -2 * cs, 1 + alpha, 1 + alpha, -2 * cs, 1 - alpha);
        }
    }

    /// <summary>A first-order (6 dB/oct) low- or high-pass, by the bilinear transform with prewarping.</summary>
    public static Biquad FirstOrder(bool high, double freq, double fs)
    {
        double k = Math.Tan(Math.PI * freq / fs);
        double a0 = k + 1;
        double a1 = (k - 1) / a0;
        return high ? new Biquad(1 / a0, -1 / a0, 0, a1, 0) : new Biquad(k / a0, k / a0, 0, a1, 0);
    }

    /// <summary>|H(e^jw)| in dB.</summary>
    public double MagnitudeDb(double w) => MagnitudeDb(new Trig(w));

    /// <summary>The same with the cosines and sines worked out once for many sections.</summary>
    internal double MagnitudeDb(in Trig t)
    {
        double nr = B0 + B1 * t.C1 + B2 * t.C2;
        double ni = -(B1 * t.S1 + B2 * t.S2);
        double dr = 1 + A1 * t.C1 + A2 * t.C2;
        double di = -(A1 * t.S1 + A2 * t.S2);
        return 10 * Math.Log10(Math.Max(1e-30, (nr * nr + ni * ni) / (dr * dr + di * di)));
    }
}

/// <summary>cos w, sin w, cos 2w, sin 2w for one frequency: shared by every section evaluated there.</summary>
internal readonly struct Trig(double w)
{
    public readonly double C1 = Math.Cos(w);
    public readonly double S1 = Math.Sin(w);
    public readonly double C2 = Math.Cos(2 * w);
    public readonly double S2 = Math.Sin(2 * w);
}

public static partial class EqMath
{
    /// <summary>Lowest and highest gains designed for: beyond this a filter is a mistake, not a setting.</summary>
    public const double GainLimit = 30;

    /// <summary>The rate the curve is drawn at (EqCurve.svelte's <c>FS</c>).</summary>
    public const double DrawRate = 48000;

    /// <summary>Swift's and JavaScript's rounding of a half: away from zero (.NET's own goes to even).</summary>
    public static double Round(double v) => Math.Round(v, MidpointRounding.AwayFromZero);

    /// <summary>The sections that realise <paramref name="b"/> at <paramref name="fs"/> (none when the band does nothing at this rate).</summary>
    public static IReadOnlyList<Biquad> Sections(EqBand b, double fs)
    {
        if (!b.Enabled)
        {
            return [];
        }
        double limit = fs * 0.49;
        double q = Math.Min(50, Math.Max(0.05, b.Q));
        double gain = Math.Min(GainLimit, Math.Max(-GainLimit, b.Gain));
        double f = b.Freq;
        // Above Nyquist these do nothing to anything that can play.
        if ((b.Kind is FilterKind.Peak or FilterKind.Notch or FilterKind.AllPass or FilterKind.LowPass) && f >= limit)
        {
            return [];
        }
        if (b.Kind == FilterKind.BandPass && f >= limit)
        {
            return [Biquad.Rbj(FilterKind.BandPass, limit, 0, q, fs)];
        }
        if (b.Kind == FilterKind.HighShelf && f >= fs / 2)
        {
            return [];
        }
        if (b.Kind.HasGain() && gain == 0)
        {
            return [];
        }
        if (b.Kind.HasSlope())
        {
            bool high = b.Kind == FilterKind.HighPass;
            double fc = Math.Min(f, limit);
            int order = Math.Min(48, Math.Max(6, b.Slope)) / 6;
            if (order == 2)
            {
                return [Biquad.Rbj(b.Kind, fc, 0, q, fs)];
            }
            var output = new List<Biquad>();
            if (order % 2 == 1)
            {
                output.Add(Biquad.FirstOrder(high, fc, fs));
            }
            // Butterworth pole pairs.
            for (int k = 1; k <= order / 2; k++)
            {
                double theta = order % 2 == 0 ? (2 * k - 1) * Math.PI / (2 * order) : k * Math.PI / order;
                output.Add(Biquad.Rbj(b.Kind, fc, 0, 1 / (2 * Math.Cos(theta)), fs));
            }
            return output;
        }
        return [Biquad.Rbj(b.Kind, Math.Min(f, limit), gain, q, fs)];
    }

    /// <summary>The free-form curve's gain at <paramref name="f"/> (0 with no curve), interpolated on log frequency.</summary>
    public static double CurveDb(EqPreset p, double f)
    {
        var c = p.Curve;
        if (c.Count == 0)
        {
            return 0;
        }
        if (f <= c[0].Hz)
        {
            return c[0].Db;
        }
        if (f >= c[^1].Hz)
        {
            return c[^1].Db;
        }
        int i = 1;
        while (c[i].Hz <= f)
        {
            i++;
        }
        var (a, b) = (c[i - 1], c[i]);
        return a.Db + (b.Db - a.Db) * Math.Log(f / a.Hz) / Math.Log(b.Hz / a.Hz);
    }

    /// <summary>One band's response alone (dB), on or off.</summary>
    public static double BandDb(EqBand b, double f, double fs)
    {
        var t = new Trig(2 * Math.PI * f / fs);
        double db = 0;
        foreach (var s in Sections(b with { Enabled = true }, fs))
        {
            db += s.MagnitudeDb(t);
        }
        return db;
    }

    /// <summary>The highest boost of the shape over the audible range, either channel (0 or more).</summary>
    public static double MaxBoostDb(EqPreset p, double fs = DrawRate)
    {
        double top = Math.Min(fs / 2, 22000);
        var freqs = new List<double>(481 + p.Bands.Count + p.Curve.Count);
        for (int i = 0; i <= 480; i++)
        {
            freqs.Add(10 * Math.Pow(top / 10, i / 480.0));
        }
        freqs.AddRange(p.Bands.Where(b => b.Enabled && b.Freq < top).Select(b => b.Freq));
        freqs.AddRange(p.Curve.Select(c => c.Hz).Where(hz => hz < top));
        var d = new EqDesign(p, fs);
        int channels = p.Bands.Any(b => b.Channels != BandChannels.Both) ? 2 : 1;
        double most = 0;
        for (int ch = 0; ch < channels; ch++)
        {
            foreach (double f in freqs)
            {
                most = Math.Max(most, d.Shape(f, ch));
            }
        }
        return most;
    }

    /// <summary>The preamp in effect (dB): the one set, or the automatic one.</summary>
    public static double EffectivePreamp(EqPreset p, double fs = DrawRate) => p.AutoPreamp ? -MaxBoostDb(p, fs) : p.Preamp;

    /// <summary>Channel <paramref name="ch"/>'s gain from the preamp in effect and the balance (dB).</summary>
    public static double ChannelGainDb(EqPreset p, int ch, double preamp) =>
        ch == 0 ? preamp - Math.Max(0, p.Balance) : preamp - Math.Max(0, -p.Balance);

    /// <summary>The whole response of channel <paramref name="ch"/> at <paramref name="f"/> (dB): what plays.</summary>
    public static double ResponseDb(EqPreset p, double f, int ch, double fs = DrawRate) =>
        ChannelGainDb(p, ch, EffectivePreamp(p, fs)) + new EqDesign(p, fs).Shape(f, ch);

    /// <summary>Left and right differ (bands for one channel, or the balance).</summary>
    public static bool IsSplit(EqPreset p) => p.Balance != 0 || p.Bands.Any(b => b.Enabled && b.Channels != BandChannels.Both);

    /// <summary><paramref name="n"/> frequencies from <paramref name="lo"/> to <paramref name="hi"/>, evenly spaced on a log scale.</summary>
    public static double[] Logspace(double lo, double hi, int n)
    {
        var output = new double[n];
        for (int i = 0; i < n; i++)
        {
            output[i] = lo * Math.Pow(hi / lo, (double)i / (n - 1));
        }
        return output;
    }

    /// <summary>The preamp would let the curve go past full scale (the web's <c>clips</c>).</summary>
    public static bool Clips(EqPreset p) => !p.AutoPreamp && MaxBoostDb(p) + p.Preamp > 0.05;

    // MARK: The editor's rules (Equalizer.svelte and EqCurve.svelte)

    /// <summary>The curve's frequency span.</summary>
    public const double Lo = 20;
    public const double Hi = 20000;

    /// <summary>The vertical lines (every 10, 100, 1000 Hz ...).</summary>
    public static readonly IReadOnlyList<double> GridHz = [20, 30, 40, 50, 60, 70, 80, 90, 100, 200, 300, 400, 500, 600, 700, 800, 900, 1000, 2000, 3000, 4000, 5000, 6000, 7000, 8000, 9000, 10000, 20000];

    public static bool IsDecade(double f) => f is 100 or 1000 or 10000;

    /// <summary>The frequencies written under the curve.</summary>
    public static readonly IReadOnlyList<double> LabelHz = [20, 50, 100, 200, 500, 1000, 2000, 5000, 10000, 20000];

    /// <summary>The ± dB scales offered.</summary>
    public static readonly IReadOnlyList<int> Ranges = [6, 12, 24];

    /// <summary>The slopes offered for the passes.</summary>
    public static readonly IReadOnlyList<int> Slopes = [6, 12, 18, 24, 36, 48];

    /// <summary>The dB grid's step at a scale: 2, 3 or 6 dB.</summary>
    public static int DbStep(int range) => range <= 6 ? 2 : range <= 12 ? 3 : 6;

    /// <summary>The dB lines, from -range to +range.</summary>
    public static IReadOnlyList<int> DbLines(int range)
    {
        int step = DbStep(range);
        int half = range / step;
        return [.. Enumerable.Range(0, half * 2 + 1).Select(i => (i - half) * step)];
    }

    /// <summary>How many points the curve is drawn with across <paramref name="width"/> points.</summary>
    public static int CurvePoints(double width) => Math.Max(64, (int)Round(width / 2));

    /// <summary>A dragged band's frequency: tenths below 100 Hz, whole hertz below 1 kHz, tens above.</summary>
    public static double RoundF(double f) => f < 100 ? Round(f * 10) / 10 : f < 1000 ? Round(f) : Round(f / 10) * 10;

    /// <summary>A dragged band's gain: tenths of a dB.</summary>
    public static double RoundG(double g) => Round(g * 10) / 10;

    /// <summary>Where a band's dot sits: its gain, or for a kind without one its response at its frequency.</summary>
    public static double NodeDb(EqBand b) => b.Kind.HasGain() ? b.Gain : BandDb(b, b.Freq, DrawRate);

    /// <summary>A band's Q after the wheel widened or narrowed it by <paramref name="ratio"/> (three decimals).</summary>
    public static double PinchedQ(double q, double ratio) => Round(Math.Min(50, Math.Max(0.05, q / ratio)) * 1000) / 1000;

    /// <summary>One step of Q up or down (the web's arrow keys and [ ]: 10 %, three decimals).</summary>
    public static double SteppedQ(double q, bool up) =>
        up ? Math.Min(50, Round(q * 1.1 * 1000) / 1000) : Math.Max(0.05, Round(q / 1.1 * 1000) / 1000);

    /// <summary>One step of frequency (the web's arrow keys: a 24th of an octave, a 6th with Shift).</summary>
    public static double SteppedF(double f, bool up, bool big = false)
    {
        double step = Math.Pow(2, big ? 1.0 / 6 : 1.0 / 24);
        return RoundF(up ? Math.Min(22000, f * step) : Math.Max(10, f / step));
    }

    /// <summary>One step of gain (a tenth of a dB, 1 dB with Shift).</summary>
    public static double SteppedG(double g, bool up, bool big = false)
    {
        double step = big ? 1.0 : 0.1;
        return RoundG(up ? Math.Min(30, g + step) : Math.Max(-30, g - step));
    }

    /// <summary>"Add band": in the widest gap between the bands (on a log scale), rounded as a person would.</summary>
    public static double NewBandFreq(IEnumerable<EqBand> bands)
    {
        double[] fs = [20.0, .. bands.Select(b => b.Freq).Order(), 20000.0];
        double best = 1000;
        double gap = 0;
        for (int i = 1; i < fs.Length; i++)
        {
            double g = Math.Log(fs[i] / fs[i - 1]);
            if (g > gap)
            {
                gap = g;
                best = Math.Sqrt(fs[i] * fs[i - 1]);
            }
        }
        return best < 100 ? Round(best) : Round(best / 10) * 10;
    }

    /// <summary><paramref name="name"/>, else "name 2", "name 3" ..., whichever no preset is called yet.</summary>
    public static string UniqueName(string name, IEnumerable<string> names)
    {
        var taken = names.ToHashSet();
        if (!taken.Contains(name))
        {
            return name;
        }
        int i = 2;
        while (taken.Contains($"{name} {i}"))
        {
            i++;
        }
        return $"{name} {i}";
    }

    [GeneratedRegex(@"^[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?")]
    private static partial Regex LeadingNumber();

    /// <summary>
    /// A typed number (Equalizer.svelte's <c>parse</c> and <c>numInput</c>): spaces dropped, a
    /// typographic minus and a decimal comma taken, and with <paramref name="k"/> a "k" suffix for
    /// thousands ("2.5k"). Null when it isn't one (the field then goes back to what it was).
    /// </summary>
    public static double? ParseTyped(string raw, bool k = false)
    {
        string s = raw.Trim();
        double mult = 1;
        if (k && s.EndsWith("k", StringComparison.OrdinalIgnoreCase))
        {
            mult = 1000;
            s = s[..^1];
        }
        string clean = new([.. s.Where(c => !char.IsWhiteSpace(c))]);
        int minus = clean.IndexOf('−', StringComparison.Ordinal);
        if (minus >= 0)
        {
            clean = clean[..minus] + "-" + clean[(minus + 1)..];
        }
        int comma = clean.IndexOf(',', StringComparison.Ordinal);
        if (comma >= 0)
        {
            clean = clean[..comma] + "." + clean[(comma + 1)..];
        }
        // (JavaScript's parseFloat: the longest number at the start, the rest ignored.)
        var m = LeadingNumber().Match(clean);
        if (!m.Success || !double.TryParse(m.Value, NumberStyles.Float, CultureInfo.InvariantCulture, out double v) || !double.IsFinite(v))
        {
            return null;
        }
        return v * mult;
    }

    /// <summary>
    /// The preset the editor shows on the output with settings key <paramref name="key"/>: the one
    /// it plays, else the one it played last, else the one chosen last anywhere. Switching the EQ
    /// on there plays it.
    /// </summary>
    public static string? EditId(EqState s, string key)
    {
        if (s.Devices.TryGetValue(key, out var b) && b.Mode == "preset")
        {
            return b.Id;
        }
        if (s.Last.TryGetValue(key, out string? own) && s.Presets.Any(p => p.Id == own))
        {
            return own;
        }
        return s.ActiveId ?? s.Presets.FirstOrDefault()?.Id;
    }

    /// <summary>
    /// The preset shown is heard on that output (no binding but the earlier versions' switch on:
    /// the moment before the start-up adoption, when every output played the one preset).
    /// </summary>
    public static bool Heard(EqState s, string key)
    {
        string? id = EditId(s, key);
        if (!s.Presets.Any(p => p.Id == id))
        {
            return false;
        }
        if (s.Devices.TryGetValue(key, out var b))
        {
            return b.Mode == "preset";
        }
        return !s.PerDevice && s.Enabled;
    }

    /// <summary>A new band (eqmath.ts's <c>newBand</c>).</summary>
    public static EqBand NewBand(FilterKind kind = FilterKind.Peak, double freq = 1000, double gain = 0, double q = 1, int slope = 12) =>
        new() { Kind = kind, Freq = freq, Gain = gain, Q = q, Slope = slope };

    /// <summary>An empty preset, the automatic preamp on (eqmath.ts's <c>emptyPreset</c>).</summary>
    public static EqPreset EmptyPreset(string name) => new() { Name = name, AutoPreamp = true };
}

/// <summary>A preset's sections per channel, designed once for drawing many points.</summary>
public sealed class EqDesign
{
    private readonly EqPreset preset;
    private readonly double fs;
    private readonly Biquad[][] perChannel;

    public EqDesign(EqPreset p, double fs = EqMath.DrawRate)
    {
        preset = p;
        this.fs = fs;
        perChannel = [.. Enumerable.Range(0, 2).Select(ch => p.Bands.Where(b => b.Enabled && b.Channels.Covers(ch)).SelectMany(b => EqMath.Sections(b, fs)).ToArray())];
    }

    /// <summary>The bands' and curve's gain at <paramref name="f"/> for channel <paramref name="ch"/> (no preamp or balance).</summary>
    public double Shape(double f, int ch)
    {
        var t = new Trig(2 * Math.PI * f / fs);
        double db = EqMath.CurveDb(preset, f);
        foreach (var s in perChannel[ch])
        {
            db += s.MagnitudeDb(t);
        }
        return db;
    }
}

/// <summary>A starting point for a new preset (eqmath.ts's <c>TEMPLATES</c>): its key (<c>eq.tpl.&lt;key&gt;</c>) and the preset it makes.</summary>
public sealed record EqTemplate(string Key, IReadOnlyList<EqBand> Bands)
{
    public EqPreset Make(string name) => EqMath.EmptyPreset(name) with { Bands = [.. Bands] };

    public static readonly IReadOnlyList<EqTemplate> All =
    [
        new("empty", []),
        new("graphic10", [.. new[] { 31.5, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16000 }.Select(f => EqMath.NewBand(freq: f, q: 1.41))]),
        new("graphic31", [.. new[] { 20, 25, 31.5, 40, 50, 63, 80, 100, 125, 160, 200, 250, 315, 400, 500, 630, 800, 1000, 1250, 1600, 2000, 2500, 3150, 4000, 5000, 6300, 8000, 10000, 12500, 16000, 20000 }.Select(f => EqMath.NewBand(freq: f, q: 4.32))]),
        new("tone", [EqMath.NewBand(FilterKind.LowShelf, 105, q: 0.71), EqMath.NewBand(freq: 1000, q: 0.7), EqMath.NewBand(FilterKind.HighShelf, 10000, q: 0.71)]),
        new("headphone",
        [
            EqMath.NewBand(FilterKind.HighPass, 15, q: 0.71, slope: 12),
            EqMath.NewBand(FilterKind.LowShelf, 105, q: 0.71),
            EqMath.NewBand(freq: 200, q: 1),
            EqMath.NewBand(freq: 1000, q: 1),
            EqMath.NewBand(freq: 3000, q: 2),
            EqMath.NewBand(freq: 6000, q: 3),
            EqMath.NewBand(FilterKind.HighShelf, 10000, q: 0.71),
        ]),
    ];
}

/// <summary>
/// The curve's scale for a plot <see cref="Width"/> x <see cref="Height"/> showing ±
/// <see cref="Range"/> dB, with <see cref="PadT"/> and <see cref="PadB"/> kept free above and
/// below (EqCurve.svelte's <c>x</c>, <c>fx</c>, <c>y</c>, <c>dby</c>).
/// </summary>
public readonly record struct CurveScale(double Width, double Height, int Range, double PadT = 10, double PadB = 22)
{
    public double PlotH => Height - PadT - PadB;

    public double X(double f) => Math.Log10(f / EqMath.Lo) / Math.Log10(EqMath.Hi / EqMath.Lo) * Width;

    public double Fx(double px) => EqMath.Lo * Math.Pow(EqMath.Hi / EqMath.Lo, Math.Min(1, Math.Max(0, px / Width)));

    public double Y(double db)
    {
        double r = Range;
        return PadT + PlotH / 2 - Math.Max(-r * 1.2, Math.Min(r * 1.2, db)) / r * (PlotH / 2);
    }

    public double Dby(double py) => (PadT + PlotH / 2 - py) / (PlotH / 2) * Range;
}
