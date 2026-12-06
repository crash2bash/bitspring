using System.Text.Json;
using System.Text.Json.Serialization;

namespace BitSpring.Model;

// The equalizer's data, as the commands answer it (api.ts's EqBand, EqPreset, StoredPreset,
// EqState, EqChanged; crates/engine/src/dsp/eq.rs and apps/desktop/src-tauri/src/eq.rs on the
// Rust side; the Apple app's Eq.swift). A key the core leaves out reads as the engine's default
// (its structs are `#[serde(default)]`): the properties' initial values. Settable properties,
// for the reason Types.cs gives.

/// <summary>A band's filter.</summary>
[JsonConverter(typeof(JsonStringEnumConverter<FilterKind>))]
public enum FilterKind
{
    [JsonStringEnumMemberName("peak")] Peak,
    [JsonStringEnumMemberName("lowShelf")] LowShelf,
    [JsonStringEnumMemberName("highShelf")] HighShelf,
    [JsonStringEnumMemberName("lowPass")] LowPass,
    [JsonStringEnumMemberName("highPass")] HighPass,
    [JsonStringEnumMemberName("bandPass")] BandPass,
    [JsonStringEnumMemberName("notch")] Notch,
    [JsonStringEnumMemberName("allPass")] AllPass,
}

/// <summary>Which channels a band acts on.</summary>
[JsonConverter(typeof(JsonStringEnumConverter<BandChannels>))]
public enum BandChannels
{
    [JsonStringEnumMemberName("both")] Both,
    [JsonStringEnumMemberName("left")] Left,
    [JsonStringEnumMemberName("right")] Right,
}

[JsonConverter(typeof(JsonStringEnumConverter<EqPhase>))]
public enum EqPhase
{
    [JsonStringEnumMemberName("minimum")] Minimum,
    [JsonStringEnumMemberName("linear")] Linear,
}

/// <summary>The formats the core writes a preset in (<c>eq_export</c>).</summary>
[JsonConverter(typeof(JsonStringEnumConverter<EqFormat>))]
public enum EqFormat
{
    [JsonStringEnumMemberName("apo")] Apo,
    [JsonStringEnumMemberName("graphicEq")] GraphicEq,
    [JsonStringEnumMemberName("easyEffects")] EasyEffects,
    [JsonStringEnumMemberName("csv")] Csv,
    [JsonStringEnumMemberName("hifi")] Hifi,
}

public static class EqKinds
{
    /// <summary>Every kind, in the menu's order.</summary>
    public static readonly IReadOnlyList<FilterKind> All = Enum.GetValues<FilterKind>();

    /// <summary>The channel choices, in the menu's order.</summary>
    public static readonly IReadOnlyList<BandChannels> Channels = Enum.GetValues<BandChannels>();

    /// <summary>Peak and the shelves have a gain.</summary>
    public static bool HasGain(this FilterKind k) => k is FilterKind.Peak or FilterKind.LowShelf or FilterKind.HighShelf;

    /// <summary>The passes have a slope (dB per octave) as well as a Q.</summary>
    public static bool HasSlope(this FilterKind k) => k is FilterKind.LowPass or FilterKind.HighPass;

    /// <summary>The name its translation key uses (<c>eq.kind.lowShelf</c>).</summary>
    public static string Key(this FilterKind k) => k switch
    {
        FilterKind.Peak => "peak",
        FilterKind.LowShelf => "lowShelf",
        FilterKind.HighShelf => "highShelf",
        FilterKind.LowPass => "lowPass",
        FilterKind.HighPass => "highPass",
        FilterKind.BandPass => "bandPass",
        FilterKind.Notch => "notch",
        _ => "allPass",
    };

    public static string Key(this BandChannels c) => c switch
    {
        BandChannels.Left => "left",
        BandChannels.Right => "right",
        _ => "both",
    };

    /// <summary>Channel <paramref name="ch"/> (0 left, 1 right) is one of them.</summary>
    public static bool Covers(this BandChannels c, int ch) => c switch
    {
        BandChannels.Both => true,
        BandChannels.Left => ch == 0,
        _ => ch == 1,
    };

    /// <summary>The file's extension.</summary>
    public static string Ext(this EqFormat f) => f switch
    {
        EqFormat.Apo or EqFormat.GraphicEq => "txt",
        EqFormat.Csv => "csv",
        _ => "json",
    };

    public static string Key(this EqFormat f) => f switch
    {
        EqFormat.Apo => "apo",
        EqFormat.GraphicEq => "graphicEq",
        EqFormat.EasyEffects => "easyEffects",
        EqFormat.Csv => "csv",
        _ => "hifi",
    };

    /// <summary>The formats the Export menu offers, in its order (the web's <c>FORMATS</c>).</summary>
    public static readonly IReadOnlyList<EqFormat> Menu = [EqFormat.Apo, EqFormat.GraphicEq, EqFormat.EasyEffects, EqFormat.Csv, EqFormat.Hifi];
}

public sealed record EqBand
{
    public bool Enabled { get; set; } = true;
    public FilterKind Kind { get; set; } = FilterKind.Peak;
    /// <summary>Centre or corner frequency, Hz.</summary>
    public double Freq { get; set; } = 1000;
    /// <summary>dB (peak and shelves).</summary>
    public double Gain { get; set; }
    public double Q { get; set; } = 1;
    /// <summary>dB per octave for the passes: 6 ... 48. At 12 the filter is one biquad with this band's Q; the other slopes are Butterworth.</summary>
    public int Slope { get; set; } = 12;
    public BandChannels Channels { get; set; } = BandChannels.Both;
}

/// <summary>A point of a free-form curve (GraphicEQ): <c>[Hz, dB]</c> in JSON.</summary>
[JsonConverter(typeof(CurvePointConverter))]
public readonly record struct CurvePoint(double Hz, double Db);

public sealed class CurvePointConverter : JsonConverter<CurvePoint>
{
    public override CurvePoint Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType != JsonTokenType.StartArray)
        {
            throw new JsonException("a curve point is [Hz, dB]");
        }
        reader.Read();
        double hz = reader.GetDouble();
        reader.Read();
        double db = reader.GetDouble();
        reader.Read();
        // (Anything after the two numbers is the core's business, not ours.)
        while (reader.TokenType != JsonTokenType.EndArray)
        {
            reader.Skip();
            reader.Read();
        }
        return new CurvePoint(hz, db);
    }

    public override void Write(Utf8JsonWriter writer, CurvePoint value, JsonSerializerOptions options)
    {
        writer.WriteStartArray();
        writer.WriteNumberValue(value.Hz);
        writer.WriteNumberValue(value.Db);
        writer.WriteEndArray();
    }
}

/// <summary>A preset as the editor changes it (what <c>eq_save</c> takes). Equal when every value is.</summary>
public sealed record EqPreset
{
    public string Name { get; set; } = "";
    /// <summary>dB; ignored while <see cref="AutoPreamp"/> is on.</summary>
    public double Preamp { get; set; }
    /// <summary>Lower the level by exactly the curve's highest boost, so the EQ can never clip.</summary>
    public bool AutoPreamp { get; set; }
    /// <summary>dB; positive turns the left channel down (the image moves right), negative the right.</summary>
    public double Balance { get; set; }
    public IReadOnlyList<EqBand> Bands { get; set; } = [];
    /// <summary>A free-form curve (GraphicEQ), interpolated on a log-frequency axis.</summary>
    public IReadOnlyList<CurvePoint> Curve { get; set; } = [];
    public EqPhase Phase { get; set; } = EqPhase.Minimum;

    public bool Equals(EqPreset? other) =>
        other is not null && Name == other.Name && Preamp.Equals(other.Preamp) && AutoPreamp == other.AutoPreamp
        && Balance.Equals(other.Balance) && Phase == other.Phase && Bands.SequenceEqual(other.Bands) && Curve.SequenceEqual(other.Curve);

    public override int GetHashCode() => HashCode.Combine(Name, Preamp, AutoPreamp, Balance, Phase, Bands.Count, Curve.Count);

    /// <summary>The same with band <paramref name="i"/> changed by <paramref name="change"/>.</summary>
    public EqPreset WithBand(int i, Func<EqBand, EqBand> change)
    {
        var bands = Bands.ToList();
        bands[i] = change(bands[i]);
        return this with { Bands = bands };
    }
}

/// <summary>
/// A preset as the core keeps it: its id and when it last changed, besides the preset's own keys
/// (<c>#[serde(flatten)]</c>, so they are its properties here too).
/// </summary>
public sealed record StoredPreset
{
    public string Id { get; set; } = "";
    /// <summary>Seconds since 1970.</summary>
    public long Updated { get; set; }
    public string Name { get; set; } = "";
    public double Preamp { get; set; }
    public bool AutoPreamp { get; set; }
    public double Balance { get; set; }
    public IReadOnlyList<EqBand> Bands { get; set; } = [];
    public IReadOnlyList<CurvePoint> Curve { get; set; } = [];
    public EqPhase Phase { get; set; } = EqPhase.Minimum;

    /// <summary>The preset itself.</summary>
    [JsonIgnore]
    public EqPreset Preset => new()
    {
        Name = Name,
        Preamp = Preamp,
        AutoPreamp = AutoPreamp,
        Balance = Balance,
        Bands = Bands,
        Curve = Curve,
        Phase = Phase,
    };

    public static StoredPreset Of(string id, EqPreset p, long updated = 0) => new()
    {
        Id = id,
        Updated = updated,
        Name = p.Name,
        Preamp = p.Preamp,
        AutoPreamp = p.AutoPreamp,
        Balance = p.Balance,
        Bands = p.Bands,
        Curve = p.Curve,
        Phase = p.Phase,
    };
}

/// <summary>An output's EQ binding (<c>{"mode":"off"}</c> or <c>{"mode":"preset","id":...}</c>).</summary>
public sealed record DeviceEq
{
    public string Mode { get; set; } = "off";
    public string? Id { get; set; }

    public static DeviceEq Off => new();

    public static DeviceEq PresetOf(string id) => new() { Mode = "preset", Id = id };
}

/// <summary>The EQ state (<c>eq_state</c>): the presets, which one each output plays, the compare switch.</summary>
public sealed record EqState
{
    public IReadOnlyList<StoredPreset> Presets { get; set; } = [];
    /// <summary>The preset chosen last, on any output: what the editor shows on an output with none of its own.</summary>
    public string? ActiveId { get; set; }
    /// <summary>Earlier versions' one switch for every output: while <see cref="PerDevice"/> is false, <see cref="ActiveId"/> plays on every output without a binding. The start-up adoption switches it off for good.</summary>
    public bool Enabled { get; set; }
    /// <summary>The EQ belongs to each output: set by the adoption.</summary>
    public bool PerDevice { get; set; }
    /// <summary>Compare: the music plays without the EQ, at its average loudness.</summary>
    public bool Bypass { get; set; }
    /// <summary>Each output's binding, by settings key.</summary>
    public IReadOnlyDictionary<string, DeviceEq> Devices { get; set; } = new Dictionary<string, DeviceEq>();
    /// <summary>The preset each output last played, by settings key: what switching it on again comes back to.</summary>
    public IReadOnlyDictionary<string, string> Last { get; set; } = new Dictionary<string, string>();
    /// <summary>The settings key of the output that plays now, and the preset in effect there.</summary>
    public string? PlayingOn { get; set; }
    public string? EffectiveId { get; set; }

    /// <summary>
    /// The id of the EQ preset that plays on the output with settings key <paramref name="key"/>
    /// (null: EQ off there). An output without a binding plays without, except in an earlier
    /// version's state (one EQ for every output).
    /// </summary>
    public string? PlayingId(string key)
    {
        string? id = Devices.TryGetValue(key, out var binding)
            ? (binding.Mode == "preset" ? binding.Id : null)
            : (!PerDevice && Enabled ? ActiveId : null);
        return Presets.Any(p => p.Id == id) ? id : null;
    }

    /// <summary>The name of the EQ preset that plays on the output with settings key <paramref name="key"/>.</summary>
    public string? PresetName(string key) => Preset(PlayingId(key))?.Name;

    public StoredPreset? Preset(string? id) => id is null ? null : Presets.FirstOrDefault(p => p.Id == id);
}

/// <summary>
/// What a change to the EQ answers: the state after it, and the new signal path when what plays
/// had to restart (an EQ switched on or off, a different filter layout) or its name changed.
/// </summary>
public sealed record EqChanged
{
    public EqState State { get; set; } = new();
    public Signal? Signal { get; set; }
}

/// <summary>
/// What an import answers: the new presets' ids, in the order made (the first plays on the output
/// the import was made for), and the change (its keys beside <c>ids</c>).
/// </summary>
public sealed record EqImported
{
    public IReadOnlyList<string> Ids { get; set; } = [];
    public EqState State { get; set; } = new();
    public Signal? Signal { get; set; }

    [JsonIgnore]
    public EqChanged Changed => new() { State = State, Signal = Signal };
}

/// <summary>A headphone profile built into the core (<c>eq_headphones</c>): the model and whose measurement.</summary>
public sealed record HeadphoneProfile
{
    public string Name { get; set; } = "";
    public string Source { get; set; } = "";
}

/// <summary>An entry of AutoEQ's whole catalogue (<c>eq_catalog</c>): the model, whose measurement, and on what rig.</summary>
public sealed record CatalogEntry
{
    public string Name { get; set; } = "";
    public string Source { get; set; } = "";
    public string? Rig { get; set; }
}
