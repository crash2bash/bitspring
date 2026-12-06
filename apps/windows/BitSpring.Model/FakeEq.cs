using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using BitSpring.Core;

namespace BitSpring.Model;

/// <summary>
/// The stand-in core's equalizer (<see cref="FakeBackend"/>'s <c>eq_*</c> commands; the Apple app's
/// FakeEq.swift): the presets and bindings as apps/desktop/src-tauri/src/eq.rs keeps them, a few
/// dozen built-in headphone profiles and a catalogue of a few thousand made-up measurements to
/// search, and import and export of Equalizer APO text and the app's own JSON. It plays nothing:
/// the curve is <see cref="EqMath"/>'s.
/// </summary>
public sealed class FakeEq
{
    private static readonly ModelJson Json = ModelJson.Default;

    /// <summary>When the design's presets last changed (seconds since 1970).</summary>
    private const long DesignUpdated = 1_764_700_000;

    public FakeEq(EqState? state = null)
    {
        State = state ?? new EqState { PerDevice = true };
        next = State.Presets.Count + 1;
    }

    public EqState State { get; set; }

    /// <summary>The next new preset's number.</summary>
    private int next;

    /// <summary><c>eq_save</c> calls that wrote to disk (<c>persist</c>), for tests.</summary>
    public int Writes { get; set; }

    private string NewId() => $"eq{next++}";

    /// <summary><paramref name="preset"/> kept (sanitised as the core does), with a fresh id.</summary>
    public string Add(EqPreset preset)
    {
        var p = Sanitized(preset);
        if (string.IsNullOrWhiteSpace(p.Name))
        {
            p = p with { Name = "EQ" };
        }
        string id = NewId();
        State = State with { Presets = [.. State.Presets, StoredPreset.Of(id, p, DateTimeOffset.UtcNow.ToUnixTimeSeconds())] };
        return id;
    }

    /// <summary>Preset <paramref name="id"/> changed (sanitised); false when there is none.</summary>
    public bool Update(string id, EqPreset preset)
    {
        int i = State.Presets.ToList().FindIndex(p => p.Id == id);
        if (i < 0)
        {
            return false;
        }
        var presets = State.Presets.ToList();
        presets[i] = StoredPreset.Of(id, Sanitized(preset), DateTimeOffset.UtcNow.ToUnixTimeSeconds());
        State = State with { Presets = presets };
        return true;
    }

    /// <summary>Output <paramref name="key"/> plays <paramref name="binding"/> from now on (eq.rs's <c>bind</c>).</summary>
    public void Bind(string key, DeviceEq binding)
    {
        var devices = new Dictionary<string, DeviceEq>(State.Devices) { [key] = binding };
        if (binding.Mode == "preset")
        {
            if (binding.Id is not { } id || State.Preset(id) is null)
            {
                throw Error("eqNotFound");
            }
            var last = new Dictionary<string, string>(State.Last) { [key] = id };
            State = State with { Devices = devices, Last = last, ActiveId = id };
            return;
        }
        State = State with { Devices = devices };
    }

    /// <summary>New presets <paramref name="ids"/>: the first plays on output <paramref name="key"/> and only there (eq.rs's <c>place_new</c>).</summary>
    public void PlaceNew(IReadOnlyList<string> ids, string? key)
    {
        if (ids.Count == 0)
        {
            return;
        }
        if (key is not null)
        {
            Bind(key, DeviceEq.PresetOf(ids[0]));
        }
        else
        {
            State = State with { ActiveId = ids[0] };
        }
    }

    public void Delete(string id)
    {
        var presets = State.Presets.Where(p => p.Id != id).ToList();
        State = State with
        {
            Presets = presets,
            ActiveId = State.ActiveId == id ? presets.FirstOrDefault()?.Id : State.ActiveId,
            Devices = State.Devices.Where(d => !(d.Value.Mode == "preset" && d.Value.Id == id)).ToDictionary(),
            Last = State.Last.Where(l => l.Value != id).ToDictionary(),
        };
    }

    /// <summary>The core's error <c>{"code": code}</c>.</summary>
    public static CoreException Error(string code, string? detail = null)
    {
        var json = new JsonObject { ["code"] = code };
        if (detail is not null)
        {
            json["detail"] = detail;
        }
        return CoreException.FromJson(Encoding.UTF8.GetBytes(json.ToJsonString()));
    }

    public static EqPreset Sanitized(EqPreset preset)
    {
        static double Fin(double v, double d) => double.IsFinite(v) ? v : d;
        return preset with
        {
            Preamp = Math.Clamp(Fin(preset.Preamp, 0), -60, 30),
            Balance = Math.Clamp(Fin(preset.Balance, 0), -24, 24),
            Bands = [.. preset.Bands.Select(b => b with
            {
                Freq = Math.Clamp(Fin(b.Freq, 1000), 10, 40000),
                Gain = Math.Clamp(Fin(b.Gain, 0), -30, 30),
                Q = Math.Clamp(Fin(b.Q, 0.707), 0.05, 50),
                Slope = Math.Clamp(b.Slope, 6, 48) / 6 * 6,
            })],
            Curve = [.. preset.Curve.Where(c => double.IsFinite(c.Hz) && double.IsFinite(c.Db) && c.Hz > 0).OrderBy(c => c.Hz)],
        };
    }

    // MARK: Import and export (Equalizer APO and the app's JSON; the core reads many more)

    /// <summary>Presets from <paramref name="text"/>, named <paramref name="name"/> where it doesn't say; the core's refusals as its own.</summary>
    public static IReadOnlyList<EqPreset> ImportText(string text, string name)
    {
        string body = text.Trim();
        List<EqPreset> presets;
        if (body.StartsWith('{'))
        {
            JsonObject? obj;
            try
            {
                obj = JsonNode.Parse(body) as JsonObject;
            }
            catch (JsonException)
            {
                throw Error("eqFormat");
            }
            if (obj is null)
            {
                throw Error("eqFormat");
            }
            try
            {
                if (obj["format"]?.GetValueKind() == JsonValueKind.String && obj["format"]!.GetValue<string>() == "hifi-eq")
                {
                    presets = [.. (obj["presets"] as JsonArray ?? []).Select(n => n.Deserialize(Json.EqPreset) ?? throw Error("eqFormat"))];
                }
                else if (obj.ContainsKey("bands"))
                {
                    var p = obj.Deserialize(Json.EqPreset) ?? throw Error("eqFormat");
                    presets = [p.Name.Length == 0 ? p with { Name = name } : p];
                }
                else
                {
                    throw Error("eqFormat");
                }
            }
            catch (Exception e) when (e is JsonException or InvalidOperationException or FormatException)
            {
                throw Error("eqFormat");
            }
        }
        else if (body.ToLowerInvariant().Split('\n').Any(l => l.Trim().StartsWith("filter", StringComparison.Ordinal) || l.Trim().StartsWith("preamp:", StringComparison.Ordinal)))
        {
            presets = [Apo(body, name)];
        }
        else
        {
            throw Error("eqFormat");
        }
        presets = [.. presets.Select(Sanitized)];
        if (presets.Count == 0 || presets.All(p => p.Bands.Count == 0 && p.Curve.Count == 0 && p.Preamp == 0))
        {
            throw Error("eqEmpty");
        }
        return presets;
    }

    private static readonly Dictionary<string, FilterKind> ApoKinds = new()
    {
        ["PK"] = FilterKind.Peak,
        ["PEQ"] = FilterKind.Peak,
        ["LSC"] = FilterKind.LowShelf,
        ["LS"] = FilterKind.LowShelf,
        ["HSC"] = FilterKind.HighShelf,
        ["HS"] = FilterKind.HighShelf,
        ["LP"] = FilterKind.LowPass,
        ["LPQ"] = FilterKind.LowPass,
        ["HP"] = FilterKind.HighPass,
        ["HPQ"] = FilterKind.HighPass,
        ["BP"] = FilterKind.BandPass,
        ["NO"] = FilterKind.Notch,
        ["AP"] = FilterKind.AllPass,
    };

    private static double? Number(string s) =>
        double.TryParse(s.Replace(',', '.'), NumberStyles.Float, CultureInfo.InvariantCulture, out double v) ? v : null;

    /// <summary>"Preamp: -6.4 dB" and "Filter 1: ON PK Fc 105 Hz Gain 6.0 dB Q 0.70" lines.</summary>
    public static EqPreset Apo(string text, string name)
    {
        double preamp = 0;
        List<EqBand> bands = [];
        foreach (string raw in text.Split('\n'))
        {
            string line = raw.Split('#', 2)[0].Trim();
            int colon = line.IndexOf(':', StringComparison.Ordinal);
            if (colon < 0)
            {
                continue;
            }
            string key = line[..colon].ToLowerInvariant();
            string[] words = line[(colon + 1)..].Split(' ', StringSplitOptions.RemoveEmptyEntries);
            if (key == "preamp")
            {
                preamp += words.Length > 0 ? Number(words[0]) ?? 0 : 0;
            }
            else if (key.StartsWith("filter", StringComparison.Ordinal) && words.Length >= 2 && ApoKinds.TryGetValue(words[1].ToUpperInvariant(), out var kind))
            {
                double? Value(string label)
                {
                    int i = Array.FindIndex(words, w => string.Equals(w, label, StringComparison.OrdinalIgnoreCase));
                    return i >= 0 && i + 1 < words.Length ? Number(words[i + 1]) : null;
                }
                bands.Add(new EqBand
                {
                    Enabled = words[0].Equals("ON", StringComparison.OrdinalIgnoreCase),
                    Kind = kind,
                    Freq = Value("Fc") ?? 1000,
                    Gain = Value("Gain") ?? 0,
                    Q = Value("Q") ?? 0.707,
                });
            }
        }
        return new EqPreset { Name = name, Preamp = preamp, Bands = bands };
    }

    private static string Fmt(double v, int dp)
    {
        string s = v.ToString("F" + dp, CultureInfo.InvariantCulture);
        if (s.Contains('.', StringComparison.Ordinal))
        {
            s = s.TrimEnd('0').TrimEnd('.');
        }
        return s == "-0" ? "0" : s;
    }

    public static string Export(IReadOnlyList<EqPreset> presets, EqFormat format)
    {
        if (presets.Count == 0)
        {
            return "";
        }
        var p = presets[0];
        switch (format)
        {
            case EqFormat.Hifi:
            {
                var file = new JsonObject
                {
                    ["format"] = "hifi-eq",
                    ["presets"] = new JsonArray([.. presets.Select(x => JsonSerializer.SerializeToNode(x, Json.EqPreset))]),
                    ["version"] = 1,
                };
                return file.ToJsonString(new JsonSerializerOptions { WriteIndented = true }) + "\n";
            }
            case EqFormat.Apo:
            {
                var output = new StringBuilder($"# {p.Name}\n# Exported from BitSpring\nPreamp: {Fmt(EqMath.EffectivePreamp(p), 1)} dB\n");
                for (int i = 0; i < p.Bands.Count; i++)
                {
                    var b = p.Bands[i];
                    string code = b.Kind switch
                    {
                        FilterKind.LowShelf => "LSC",
                        FilterKind.HighShelf => "HSC",
                        FilterKind.LowPass => "LPQ",
                        FilterKind.HighPass => "HPQ",
                        FilterKind.BandPass => "BP",
                        FilterKind.Notch => "NO",
                        FilterKind.AllPass => "AP",
                        _ => "PK",
                    };
                    output.Append(CultureInfo.InvariantCulture, $"Filter {i + 1}: {(b.Enabled ? "ON" : "OFF")} {code} Fc {Fmt(b.Freq, 1)} Hz Gain {Fmt(b.Gain, 1)} dB Q {Fmt(b.Q, 3)}\n");
                }
                return output.ToString();
            }
            default:
            {
                var pts = EqMath.Logspace(20, 20000, 32).Select(f => (F: f, Db: EqMath.ResponseDb(p, f, 0))).ToList();
                return format switch
                {
                    EqFormat.GraphicEq => "GraphicEQ: " + string.Join("; ", pts.Select(x => $"{Fmt(x.F, 1)} {Fmt(x.Db, 1)}")) + "\n",
                    EqFormat.Csv => "frequency,raw\n" + string.Join("\n", pts.Select(x => $"{Fmt(x.F, 2)},{Fmt(x.Db, 2)}")) + "\n",
                    _ => $"{{\"output\":{{\"equalizer#0\":{{\"num-bands\":{p.Bands.Count}}}}}}}\n",
                };
            }
        }
    }

    // MARK: Headphones

    /// <summary>
    /// A profile's preset, worked out from its name and source (the same every time): a bass
    /// shelf, a few peaks, a treble shelf, the preamp that keeps it from clipping.
    /// </summary>
    public static EqPreset ProfilePreset(string name, string source)
    {
        ulong hash = 1469598103934665603;
        foreach (byte b in Encoding.UTF8.GetBytes($"{name}|{source}"))
        {
            hash = unchecked((hash ^ b) * 1099511628211);
        }
        var random = new SeededRandom(hash);
        double Pick(double lo, double hi) => EqMath.Round(random.Next(lo, hi) * 10) / 10;
        var p = new EqPreset
        {
            Name = name,
            Bands =
            [
                new EqBand { Kind = FilterKind.LowShelf, Freq = 105, Gain = Pick(-2, 7), Q = 0.7 },
                new EqBand { Freq = EqMath.Round(random.Next(150, 400)), Gain = Pick(-4, 2), Q = Pick(0.6, 1.4) },
                new EqBand { Freq = EqMath.Round(random.Next(1500, 3500) / 10) * 10, Gain = Pick(-5, 4), Q = Pick(1, 3) },
                new EqBand { Freq = EqMath.Round(random.Next(5000, 7500) / 10) * 10, Gain = Pick(-6, 5), Q = Pick(2, 5) },
                new EqBand { Freq = EqMath.Round(random.Next(8000, 9500) / 10) * 10, Gain = Pick(-4, 3), Q = Pick(2, 6) },
                new EqBand { Kind = FilterKind.HighShelf, Freq = 10000, Gain = Pick(-4, 4), Q = 0.7 },
            ],
        };
        return p with { Preamp = -Math.Ceiling(EqMath.MaxBoostDb(p) * 10) / 10 };
    }

    /// <summary>The built-in profiles' models (popular headphones).</summary>
    public static readonly IReadOnlyList<HeadphoneProfile> BuiltIn =
    [
        .. new[]
        {
            "AirPods Pro", "AirPods Pro 2", "AirPods Max", "AKG K371", "AKG K702", "Audeze LCD-2",
            "Audio-Technica ATH-M50x", "Beyerdynamic DT 770 PRO 80 Ohm", "Beyerdynamic DT 990 PRO",
            "Bose QuietComfort 45", "Focal Clear", "HiFiMAN Ananda", "HiFiMAN Sundara", "Koss Porta Pro",
            "Moondrop Blessing 2", "Philips SHP9500", "Samsung Galaxy Buds2 Pro", "Sennheiser HD 660S2",
            "Sennheiser HD 600", "Sennheiser HD 650", "Sennheiser HD 800 S", "Sennheiser Momentum 4 Wireless",
            "Sony WH-1000XM4", "Sony WH-1000XM5", "Sony WF-1000XM5",
        }.Select(n => new HeadphoneProfile { Name = n, Source = "oratory1990" }),
    ];

    /// <summary>A catalogue of a few thousand measurements: the built-in models, measured again by others, and made-up models of the same makers.</summary>
    public static readonly IReadOnlyList<CatalogEntry> Catalog = MakeCatalog();

    private static List<CatalogEntry> MakeCatalog()
    {
        (string Source, string? Rig)[] sources = [("oratory1990", "GRAS 43AG-7"), ("crinacle", "EARS + 711"), ("Rtings", "HMS II.3"), ("Innerfidelity", null), ("Super Review", "B&K 5128")];
        List<CatalogEntry> output = [];
        // (As the mock's search for "hd 6" finds them: five models, the HD 600 measured three times.)
        Dictionary<string, int> measured = new()
        {
            ["Sennheiser HD 600"] = 3,
            ["Sennheiser HD 650"] = 4,
            ["Sennheiser HD 660S2"] = 2,
        };
        void Add(string name, int count)
        {
            for (int k = 0; k < count; k++)
            {
                output.Add(new CatalogEntry { Name = name, Source = sources[k].Source, Rig = sources[k].Rig });
            }
        }
        for (int i = 0; i < BuiltIn.Count; i++)
        {
            Add(BuiltIn[i].Name, measured.TryGetValue(BuiltIn[i].Name, out int count) ? count : 1 + i % 3);
        }
        Add("Sennheiser HD 660 S", 3);
        Add("Sennheiser HD 6XX", 2);
        (string Maker, string[] Series)[] makers =
        [
            ("Sennheiser", ["IE ", "Momentum ", "PXC "]), ("Sony", ["MDR-", "WH-", "WF-", "IER-"]),
            ("Beyerdynamic", ["DT ", "T", "Amiron ", "Xelento "]), ("Audio-Technica", ["ATH-M", "ATH-R", "ATH-AD", "ATH-W"]),
            ("AKG", ["K", "N", "K-"]), ("HiFiMAN", ["HE", "Edition ", "Arya ", "Deva "]),
            ("Audeze", ["LCD-", "MM-", "Euclid "]), ("Focal", ["Utopia ", "Elex ", "Bathys ", "Stellia "]),
            ("Moondrop", ["Aria ", "Kato ", "Variations ", "Starfield "]), ("Shure", ["SRH", "SE", "Aonic "]),
            ("Grado", ["SR", "RS", "GS"]), ("Philips", ["SHP", "Fidelio X", "TAH"]),
            ("Bose", ["QuietComfort ", "NC ", "SoundLink "]), ("Beats", ["Studio ", "Solo ", "Powerbeats "]),
            ("Samsung", ["Galaxy Buds ", "Level "]), ("Etymotic", ["ER", "ER4"]), ("Koss", ["KPH", "ESP", "UR"]),
            ("Denon", ["AH-MM", "AH-C"]), ("Fostex", ["TH", "T50RP Mk", "TR-"]), ("Meze", ["99 ", "Empyrean ", "Liric "]),
            ("Final", ["E", "A", "D"]), ("Campfire Audio", ["Andromeda ", "Solaris ", "Ara "]),
            ("Dan Clark Audio", ["Aeon ", "Ether ", "Stealth "]), ("Stax", ["SR-L", "SR-00", "SR-X"]),
            ("JBL", ["Tune ", "Live ", "Club "]), ("Jabra", ["Elite ", "Evolve "]), ("Anker", ["Soundcore Life Q", "Soundcore Liberty "]),
            ("Tin HiFi", ["T", "P"]), ("Thieaudio", ["Monarch ", "Oracle ", "Clairvoyance "]), ("7Hz", ["Timeless ", "Salnotes Zero ", "Sonus "]),
        ];
        var random = new SeededRandom(42);
        foreach (var (maker, series) in makers)
        {
            foreach (string s in series)
            {
                for (int n = 0; n < 14; n++)
                {
                    string number = s.EndsWith(' ') ? $"{n + 1}" : $"{100 + n * 50 + random.Below(40)}";
                    string name = $"{maker} {s}{number}";
                    int count = 1 + random.Below(3);
                    for (int k = 0; k < count; k++)
                    {
                        var src = sources[(n + k) % sources.Length];
                        output.Add(new CatalogEntry { Name = name, Source = src.Source, Rig = src.Rig });
                    }
                }
            }
        }
        return output;
    }

    /// <summary>
    /// The design's EQ (the mock's, win-eq.html; the Apple app's <c>demoEq</c>): "Living room", a
    /// ten-band graphic with its band 5 a peak at 500 Hz, −1.8 dB, Q 1.41 and the preamp −4.4 dB
    /// set by hand; a headphone profile; "Late night". With <paramref name="playingOn"/> the first
    /// plays on that output; else that output has it off, the one it played last.
    /// </summary>
    public static EqState Design(string q7, bool playingOn)
    {
        var smile = EqTemplate.All[1].Make("Living room");
        double[] gains = [3.4, 2.5, 1.3, -0.2, -1.8, -2.1, -0.7, 1.0, 2.2, 3.4];
        smile = smile with
        {
            Bands = [.. smile.Bands.Select((b, i) => b with { Gain = gains[i] })],
            AutoPreamp = false,
            Preamp = -4.4,
        };
        var profile = ProfilePreset("Sennheiser HD 650", "oratory1990") with { Name = "Sennheiser HD 650 (oratory1990)" };
        var night = EqTemplate.All[3].Make("Late night");
        night = night.WithBand(0, b => b with { Gain = 3 }).WithBand(2, b => b with { Gain = -2.5 }) with { Phase = EqPhase.Linear };
        return new EqState
        {
            Presets = [StoredPreset.Of("eq1", smile, DesignUpdated), StoredPreset.Of("eq2", profile, DesignUpdated), StoredPreset.Of("eq3", night, DesignUpdated)],
            ActiveId = "eq1",
            PerDevice = true,
            Devices = new Dictionary<string, DeviceEq> { [q7] = playingOn ? DeviceEq.PresetOf("eq1") : DeviceEq.Off },
            Last = new Dictionary<string, string> { [q7] = "eq1" },
        };
    }
}

/// <summary>A small random number generator with a seed (SplitMix64): the stand-in's made-up data is the same on every run.</summary>
internal sealed class SeededRandom(ulong seed)
{
    private ulong state = seed;

    public ulong Next()
    {
        unchecked
        {
            state += 0x9E3779B97F4A7C15;
            ulong z = state;
            z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9;
            z = (z ^ (z >> 27)) * 0x94D049BB133111EB;
            return z ^ (z >> 31);
        }
    }

    /// <summary>A number from <paramref name="lo"/> to <paramref name="hi"/>.</summary>
    public double Next(double lo, double hi) => lo + (hi - lo) * ((Next() >> 11) * (1.0 / (1UL << 53)));

    /// <summary>A whole number from 0 below <paramref name="n"/>.</summary>
    public int Below(int n) => (int)(Next() % (ulong)n);
}
