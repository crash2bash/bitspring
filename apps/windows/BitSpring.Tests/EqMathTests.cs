using System.Text.Json;
using System.Text.Json.Nodes;
using BitSpring.Model;

namespace BitSpring.Tests;

// The curve's maths against the engine's: Reference/eq-reference.json (the Apple app's, linked)
// holds what crates/engine/src/dsp/eq.rs computes for every kind of band at several frequencies,
// gains, Q values and slopes, and for whole presets (the automatic preamp, the balance, bands for
// one channel, a GraphicEQ curve), at 44.1 and 96 kHz. And the editor's rules, as
// Equalizer.svelte and EqCurve.svelte have them (the Apple app's EqMathTests).

public sealed class EqMathTests
{
    private sealed record BandCase(FilterKind Kind, double Freq, double Gain, double Q, int Slope, double Fs, double[] At, double[] Db);

    private sealed record PresetCase(EqPreset Preset, double Fs, double[] At, double[] Left, double[] Right, double MaxBoost, double Preamp);

    private static readonly Lazy<(List<BandCase> Bands, List<PresetCase> Presets)> Reference = new(Load);

    private static (List<BandCase>, List<PresetCase>) Load()
    {
        var root = JsonNode.Parse(File.ReadAllText(Path.Join(AppContext.BaseDirectory, "Reference", "eq-reference.json")))!;
        double[] Doubles(JsonNode? n) => [.. n!.AsArray().Select(x => x!.GetValue<double>())];
        var bands = root["bands"]!.AsArray().OfType<JsonNode>().Select(b => new BandCase(
            EqKinds.All.Single(k => k.Key() == b["kind"]!.GetValue<string>()),
            b["freq"]!.GetValue<double>(), b["gain"]!.GetValue<double>(), b["q"]!.GetValue<double>(), b["slope"]!.GetValue<int>(), b["fs"]!.GetValue<double>(),
            Doubles(b["at"]), Doubles(b["db"]))).ToList();
        var presets = root["presets"]!.AsArray().OfType<JsonNode>().Select(p => new PresetCase(
            p["preset"].Deserialize(ModelJson.Default.EqPreset)!, p["fs"]!.GetValue<double>(), Doubles(p["at"]), Doubles(p["left"]), Doubles(p["right"]),
            p["maxBoost"]!.GetValue<double>(), p["preamp"]!.GetValue<double>())).ToList();
        return (bands, presets);
    }

    /// <summary>
    /// How far <paramref name="got"/> is from the engine's <paramref name="want"/>, in dB. Deep in
    /// a notch or a pass's stop band (the engine's floor is −300 dB) both are only rounding: there
    /// the gap counts relative to the depth.
    /// </summary>
    private static double Gap(double got, double want) =>
        want < -120 && got < -120 ? Math.Abs(got - want) / Math.Abs(want) : Math.Abs(got - want);

    [Fact]
    public void EachBandAsTheEngineDesignsIt()
    {
        var (bands, _) = Reference.Value;
        Assert.True(bands.Count > 1000);
        double worst = 0;
        foreach (var c in bands)
        {
            var band = new EqBand { Kind = c.Kind, Freq = c.Freq, Gain = c.Gain, Q = c.Q, Slope = c.Slope };
            for (int i = 0; i < c.At.Length; i++)
            {
                double got = EqMath.BandDb(band, c.At[i], c.Fs);
                double e = Gap(got, c.Db[i]);
                worst = Math.Max(worst, e);
                Assert.True(e < 1e-6, $"{c.Kind} {c.Freq} Hz {c.Gain} dB Q {c.Q} slope {c.Slope} at {c.At[i]} Hz, {c.Fs}: {got} vs {c.Db[i]}");
            }
        }
        Assert.Equal(Enum.GetValues<FilterKind>().ToHashSet(), bands.Select(b => b.Kind).ToHashSet());
        Assert.Equal([44100.0, 96000.0], bands.Select(b => b.Fs).Distinct().Order());
    }

    [Fact]
    public void WholePresetsAsTheEngineHearsThem()
    {
        var (_, presets) = Reference.Value;
        Assert.NotEmpty(presets);
        foreach (var c in presets)
        {
            var p = c.Preset;
            for (int i = 0; i < c.At.Length; i++)
            {
                foreach (var (ch, want) in new[] { (0, c.Left[i]), (1, c.Right[i]) })
                {
                    double got = EqMath.ResponseDb(p, c.At[i], ch, c.Fs);
                    Assert.True(Gap(got, want) < 1e-6, $"{p.Name} ch {ch} at {c.At[i]} Hz, {c.Fs}: {got} vs {want}");
                }
            }
            Assert.True(Math.Abs(EqMath.MaxBoostDb(p, c.Fs) - c.MaxBoost) < 1e-6, $"{p.Name} {c.Fs}");
            Assert.True(Math.Abs(EqMath.EffectivePreamp(p, c.Fs) - c.Preamp) < 1e-6, $"{p.Name} {c.Fs}");
        }
    }

    [Fact]
    public void TheEngineJsonReadsAndWritesTheSame()
    {
        var (_, presets) = Reference.Value;
        var channels = presets.First(c => c.Preset.Name == "Channels").Preset;
        Assert.Equal(EqPhase.Linear, channels.Phase);
        Assert.Equal([BandChannels.Left, BandChannels.Right, BandChannels.Both, BandChannels.Both], channels.Bands.Select(b => b.Channels));
        Assert.Equal(-2, channels.Balance);
        var curve = presets.First(c => c.Preset.Name == "Curve").Preset;
        Assert.Equal(new CurvePoint(20, 3), curve.Curve[0]);
        var again = JsonSerializer.Deserialize(JsonSerializer.Serialize(curve, ModelJson.Default.EqPreset), ModelJson.Default.EqPreset);
        Assert.Equal(curve, again);
        // A preset the core keeps: its own keys beside the id.
        var state = JsonSerializer.Deserialize("""{"presets":[{"id":"eq1","updated":5,"name":"A","bands":[{"freq":100}]}]}""", ModelJson.Default.EqState)!;
        var stored = state.Presets[0];
        Assert.Equal("eq1", stored.Id);
        Assert.Equal("A", stored.Name);
        Assert.Equal([new EqBand { Freq = 100 }], stored.Preset.Bands);
        var written = JsonNode.Parse(JsonSerializer.Serialize(state, ModelJson.Default.EqState))!["presets"]![0]!;
        Assert.Equal("eq1", written["id"]!.GetValue<string>());
        Assert.Equal("A", written["name"]!.GetValue<string>());
        // An import's answer: the change beside the ids.
        var imported = JsonSerializer.Deserialize("""{"ids":["eq4"],"state":{"activeId":"eq4"},"signal":null}""", ModelJson.Default.EqImported)!;
        Assert.Equal(["eq4"], imported.Ids);
        Assert.Equal("eq4", imported.Changed.State.ActiveId);
    }

    [Fact]
    public void TheScaleAndTheGrid()
    {
        var sc = new CurveScale(600, 300, 12);
        Assert.Equal(0, sc.X(20));
        Assert.True(Math.Abs(sc.X(20000) - 600) < 1e-9);
        Assert.True(Math.Abs(sc.Fx(sc.X(1000)) - 1000) < 1e-9);
        Assert.Equal(10 + 134, sc.Y(0));
        Assert.True(Math.Abs(sc.Dby(sc.Y(6)) - 6) < 1e-9);
        // Beyond the scale the curve is held at 1.2 times it.
        Assert.Equal(sc.Y(14.4), sc.Y(100));
        Assert.Equal([-6, -4, -2, 0, 2, 4, 6], EqMath.DbLines(6));
        Assert.Equal([-12, -9, -6, -3, 0, 3, 6, 9, 12], EqMath.DbLines(12));
        Assert.Equal([-24, -18, -12, -6, 0, 6, 12, 18, 24], EqMath.DbLines(24));
        Assert.Equal(64, EqMath.CurvePoints(100));
        Assert.Equal(400, EqMath.CurvePoints(800));
    }

    [Fact]
    public void RoundingAndSteps()
    {
        Assert.Equal(31.5, EqMath.RoundF(31.46));
        Assert.Equal(440, EqMath.RoundF(440.4));
        Assert.Equal(2460, EqMath.RoundF(2456));
        Assert.Equal(-3.1, EqMath.RoundG(-3.14));
        Assert.Equal(0.705, EqMath.PinchedQ(1.41, 2));
        Assert.Equal(0.05, EqMath.PinchedQ(0.06, 2));
        Assert.Equal(1.1, EqMath.SteppedQ(1, up: true));
        Assert.Equal(0.05, EqMath.SteppedQ(0.05, up: false));
        Assert.Equal(1030, EqMath.SteppedF(1000, up: true));
        Assert.Equal(1120, EqMath.SteppedF(1000, up: true, big: true));
        Assert.Equal(30, EqMath.SteppedG(29.95, up: true));
        Assert.Equal(-1, EqMath.SteppedG(0, up: false, big: true));
        // A peak's dot at its gain; a pass's at its own response there.
        Assert.Equal(4, EqMath.NodeDb(new EqBand { Gain = 4 }));
        Assert.True(Math.Abs(EqMath.NodeDb(new EqBand { Kind = FilterKind.HighPass, Freq = 100, Q = 0.70710678 }) + 3.01) < 0.01);
    }

    [Fact]
    public void WhereANewBandGoes()
    {
        Assert.Equal(630, EqMath.NewBandFreq([]));
        // The widest gap is above 1 kHz.
        Assert.Equal(4470, EqMath.NewBandFreq([new EqBand { Freq = 100 }, new EqBand { Freq = 1000 }]));
        Assert.Equal(2000, EqMath.NewBandFreq([new EqBand { Freq = 200 }, new EqBand { Freq = 20000 }]));
        // Low down, whole hertz.
        Assert.Equal(55, EqMath.NewBandFreq([.. new double[] { 150, 300, 1000, 3000, 8000, 20000 }.Select(f => new EqBand { Freq = f })]));
    }

    [Fact]
    public void NamesAndTypedNumbers()
    {
        Assert.Equal("My EQ", EqMath.UniqueName("My EQ", []));
        Assert.Equal("My EQ 3", EqMath.UniqueName("My EQ", ["My EQ", "My EQ 2"]));
        Assert.Equal(2500, EqMath.ParseTyped("2.5k", k: true));
        Assert.Equal(-3.5, EqMath.ParseTyped("−3,5"));
        Assert.Equal(6, EqMath.ParseTyped(" +6 dB"));
        Assert.Equal(1000, EqMath.ParseTyped("1 000"));
        Assert.Null(EqMath.ParseTyped("abc"));
        Assert.Equal(2.5, EqMath.ParseTyped("2.5k"));
    }

    [Fact]
    public void WhichPresetTheEditorShowsAndWhetherItIsHeard()
    {
        var a = StoredPreset.Of("a", new EqPreset { Name = "A" });
        var b = StoredPreset.Of("b", new EqPreset { Name = "B" });
        var s = new EqState { Presets = [a, b], ActiveId = "a", PerDevice = true };
        // An output with nothing of its own: the one chosen last, not heard.
        Assert.Equal("a", EqMath.EditId(s, "q7"));
        Assert.False(EqMath.Heard(s, "q7"));
        s = s with { Devices = new Dictionary<string, DeviceEq> { ["q7"] = DeviceEq.PresetOf("b") } };
        Assert.Equal("b", EqMath.EditId(s, "q7"));
        Assert.True(EqMath.Heard(s, "q7"));
        // Off: the one it played last, not heard.
        s = s with { Devices = new Dictionary<string, DeviceEq> { ["q7"] = DeviceEq.Off }, Last = new Dictionary<string, string> { ["q7"] = "b" } };
        Assert.Equal("b", EqMath.EditId(s, "q7"));
        Assert.False(EqMath.Heard(s, "q7"));
        // An earlier version's one EQ, before the adoption: heard everywhere unbound.
        var old = new EqState { Presets = [a], ActiveId = "a", Enabled = true, PerDevice = false };
        Assert.True(EqMath.Heard(old, "speaker"));
        Assert.Null(new EqState { PerDevice = true }.PresetName("q7"));
    }

    [Fact]
    public void TemplatesAndClipping()
    {
        Assert.Equal(["empty", "graphic10", "graphic31", "tone", "headphone"], EqTemplate.All.Select(t => t.Key));
        Assert.Equal(31, EqTemplate.All[2].Bands.Count);
        var p = EqTemplate.All[1].Make("x");
        Assert.True(p.AutoPreamp && p.Bands.Count == 10 && p.Bands.All(b => b.Q == 1.41));
        var boost = p.WithBand(4, b => b with { Gain = 6 });
        Assert.False(EqMath.Clips(boost));
        boost = boost with { AutoPreamp = false, Preamp = -3 };
        Assert.True(EqMath.Clips(boost));
        boost = boost with { Preamp = -6.1 };
        Assert.False(EqMath.Clips(boost));
        Assert.False(EqMath.IsSplit(p));
        Assert.True(EqMath.IsSplit(boost with { Balance = 1 }));
    }
}
