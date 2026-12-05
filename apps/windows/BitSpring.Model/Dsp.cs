namespace BitSpring.Model;

// Each output's processing, as the web UI keeps and sends it (+page.svelte's `DSP_DEFAULTS`,
// `dspByDevice`; api.ts's `DspSettings`): kept in ui-settings.json under `dspByDevice` by each
// output's settings key, and sent to the core with `set_dsp` at the start and on every switch of
// output. Only what the player and the title bar need for now; the Enhancers panel comes with
// stage 5. Settable properties, for the reason Types.cs gives.

/// <summary>
/// The processing of one output. Missing keys read as the defaults (the web UI spreads what was
/// kept over <c>DSP_DEFAULTS</c>); a value left off is written as <c>null</c>, as the web UI
/// writes it.
/// </summary>
public sealed record DspSettings
{
    /// <summary>What an output starts with: nothing that changes a lossless signal. The core has the same.</summary>
    public static readonly DspSettings Defaults = new();

    /// <summary>Upsample to this rate (kHz); null: off.</summary>
    public double? UpsampleKhz { get; set; }
    /// <summary>The long filter; null: the standard one.</summary>
    public UpsampleFilter? UpsampleFilter { get; set; }
    /// <summary>65536 or 1048576 (Linear and Minimum only).</summary>
    public int UpsampleTaps { get; set; } = 65536;
    public Crossfeed? Crossfeed { get; set; }
    /// <summary>The impulse response file to convolve with.</summary>
    public string? Convolution { get; set; }
    /// <summary>Lossy files only: lower the level by exactly the decoded overshoot.</summary>
    public bool Headroom { get; set; } = true;
    /// <summary>Lossy files only: synthesise the octave above the encoder's low-pass.</summary>
    public bool RestoreHighs { get; set; }
    /// <summary>Volume levelling; null: off.</summary>
    public LevelMode? Level { get; set; }
    /// <summary>With other processing on: lower a track whose true peak would overshoot full scale.</summary>
    public bool PeakHeadroom { get; set; } = true;
    /// <summary>Encode PCM to DSD at this rate (64, 128, 256) and send it as DoP; null: off.</summary>
    public int? DsdOut { get; set; }
    /// <summary>The modulator for it (5 or 7).</summary>
    public int DsdOrder { get; set; } = 7;
}

/// <summary>An output's processing as kept, with the output's name as last seen.</summary>
public sealed record DspEntry
{
    public string Name { get; set; } = "";
    public DspSettings Settings { get; set; } = DspSettings.Defaults;
}

/// <summary>The impulse response loaded for convolution.</summary>
public sealed record IrInfo
{
    public string Name { get; set; } = "";
    public int Channels { get; set; }
    public double Rate { get; set; }
    public double Seconds { get; set; }
}

/// <summary>What <c>set_dsp</c> answers: the new signal path when what plays restarted with the settings, and the impulse response they load.</summary>
public sealed record DspResult
{
    public Signal? Signal { get; set; }
    public IrInfo? Convolution { get; set; }
}

/// <summary>An output's EQ binding (<c>{"mode":"off"}</c> or <c>{"mode":"preset","id":...}</c>).</summary>
public sealed record DeviceEq
{
    public string Mode { get; set; } = "off";
    public string? Id { get; set; }
}

/// <summary>A kept EQ preset, as far as the title bar needs it: its id and name (the bands come with the Equalizer, stage 6).</summary>
public sealed record EqPresetName
{
    public required string Id { get; set; }
    public string Name { get; set; } = "";
}

/// <summary>The EQ state (<c>eq_state</c>), as far as the title bar needs it: which preset plays on which output.</summary>
public sealed record EqState
{
    public IReadOnlyList<EqPresetName> Presets { get; set; } = [];
    /// <summary>The preset chosen last, on any output.</summary>
    public string? ActiveId { get; set; }
    /// <summary>Earlier versions' one switch for every output: while <see cref="PerDevice"/> is false, <see cref="ActiveId"/> plays on every output without a binding.</summary>
    public bool Enabled { get; set; }
    /// <summary>The EQ belongs to each output (set once an earlier version's EQ was adopted).</summary>
    public bool PerDevice { get; set; }
    /// <summary>Each output's binding, by settings key.</summary>
    public IReadOnlyDictionary<string, DeviceEq> Devices { get; set; } = new Dictionary<string, DeviceEq>();

    /// <summary>
    /// The name of the EQ preset that plays on the output with settings key <paramref name="key"/>
    /// (null: EQ off there). An output without a binding plays without, except in an earlier
    /// version's state (one EQ for every output).
    /// </summary>
    public string? PresetName(string key)
    {
        string? id = Devices.TryGetValue(key, out var binding)
            ? (binding.Mode == "preset" ? binding.Id : null)
            : (!PerDevice && Enabled ? ActiveId : null);
        return Presets.FirstOrDefault(p => p.Id == id)?.Name;
    }
}
