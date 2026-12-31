using System.Text.Json.Serialization;

namespace BitSpring.Model;

// The core's data, as the commands answer it. Field names are those of
// apps/desktop/src/lib/api.ts (the Rust side serialises camelCase), so one JSON reads in every UI;
// the Apple app has the same types (BitSpringModel/Types.swift), Android too (core/Types.kt). A
// field the web UI may find missing takes its default here too (the property's initial value),
// and the closed sets of words are enums spelt as api.ts spells them.
//
// The properties are settable, not init-only: System.Text.Json's source generator fills init-only
// properties in one object initializer, which writes the type's default over the initial value of
// every field the JSON leaves out. Treat the values as immutable all the same (`with` makes a
// changed copy).

/// <summary>What happens at the end of a track: the queue stops after its last one, starts over, or the track plays again.</summary>
[JsonConverter(typeof(JsonStringEnumConverter<RepeatMode>))]
public enum RepeatMode
{
    [JsonStringEnumMemberName("off")] Off,
    [JsonStringEnumMemberName("all")] All,
    [JsonStringEnumMemberName("one")] One,
}

/// <summary>The long upsampling filters (null in their place: the core's own short one).</summary>
[JsonConverter(typeof(JsonStringEnumConverter<UpsampleFilter>))]
public enum UpsampleFilter
{
    [JsonStringEnumMemberName("linear")] Linear,
    [JsonStringEnumMemberName("minimum")] Minimum,
    [JsonStringEnumMemberName("apodizing")] Apodizing,
}

[JsonConverter(typeof(JsonStringEnumConverter<Crossfeed>))]
public enum Crossfeed
{
    [JsonStringEnumMemberName("light")] Light,
    [JsonStringEnumMemberName("medium")] Medium,
    [JsonStringEnumMemberName("strong")] Strong,
}

/// <summary>What a track's gain is based on; <see cref="Peak"/>: headroom only; <see cref="Unknown"/>: not measured yet.</summary>
[JsonConverter(typeof(JsonStringEnumConverter<LevelBasis>))]
public enum LevelBasis
{
    [JsonStringEnumMemberName("track")] Track,
    [JsonStringEnumMemberName("album")] Album,
    [JsonStringEnumMemberName("peak")] Peak,
    [JsonStringEnumMemberName("unknown")] Unknown,
}

/// <summary>Volume levelling: every track, or every album, equally loud.</summary>
[JsonConverter(typeof(JsonStringEnumConverter<LevelMode>))]
public enum LevelMode
{
    [JsonStringEnumMemberName("track")] Track,
    [JsonStringEnumMemberName("album")] Album,
}

/// <summary>The words of the enums as api.ts spells them, for the translation keys built from them.</summary>
public static class Wire
{
    public static string Name(this RepeatMode mode) => mode switch
    {
        RepeatMode.All => "all",
        RepeatMode.One => "one",
        _ => "off",
    };

    public static string Name(this Crossfeed crossfeed) => crossfeed switch
    {
        Crossfeed.Light => "light",
        Crossfeed.Medium => "medium",
        _ => "strong",
    };

    public static string Name(this LevelBasis basis) => basis switch
    {
        LevelBasis.Track => "track",
        LevelBasis.Album => "album",
        LevelBasis.Peak => "peak",
        _ => "unknown",
    };
}

/// <summary>An audio output (<c>list_devices</c>).</summary>
public sealed record Device
{
    public required string Uid { get; set; }
    /// <summary>What the output's processing settings are remembered under (see api.ts): on Windows its uid.</summary>
    public string Key { get; set; } = "";
    public required string Name { get; set; }
    /// <summary>"Usb", "Bluetooth", "Hdmi", "BuiltIn", "Virtual", "Network", ...</summary>
    public string Transport { get; set; } = "";
    public int Channels { get; set; } = 2;
    /// <summary>f64 on the Rust side ("48000.0").</summary>
    public IReadOnlyList<double> Rates { get; set; } = [];
    public double NominalRate { get; set; }
    public bool IsDefault { get; set; }
    public bool BitPerfectCapable { get; set; }
    /// <summary>The highest DSD the device takes as DoP (64, 128, 256), if any.</summary>
    public int? MaxDop { get; set; }
    /// <summary>A network player (UPnP/DLNA, Chromecast), streamed to over the network.</summary>
    public bool Network { get; set; }
    public string? Model { get; set; }
    public string? Protocol { get; set; }

    /// <summary>The settings key, the uid where the core gave none.</summary>
    [JsonIgnore]
    public string SettingsKey => Key.Length > 0 ? Key : Uid;

    public bool Equals(Device? other) =>
        other is not null && Uid == other.Uid && Key == other.Key && Name == other.Name && Transport == other.Transport
        && Channels == other.Channels && Rates.SequenceEqual(other.Rates) && NominalRate == other.NominalRate
        && IsDefault == other.IsDefault && BitPerfectCapable == other.BitPerfectCapable && MaxDop == other.MaxDop
        && Network == other.Network && Model == other.Model && Protocol == other.Protocol;

    public override int GetHashCode() => HashCode.Combine(Uid, Name, NominalRate, IsDefault);
}

/// <summary>Why DoP was asked for and a DSD file plays as PCM; <see cref="Kind"/> picks which fields are set.</summary>
public sealed record DsdNote
{
    public required string Kind { get; set; }
    public string? Device { get; set; }
    public double? Khz { get; set; }
    public string? Dsd { get; set; }
    public int? Channels { get; set; }
}

/// <summary>Why DSD output was asked for and PCM plays.</summary>
public sealed record DsdOutNote
{
    public required string Kind { get; set; }
    public string? Device { get; set; }
    public string? Dsd { get; set; }
    public double? Khz { get; set; }
}

public sealed record Downmix
{
    public required string To { get; set; }
    public double GainDb { get; set; }
}

/// <summary>How the playing track reaches the DAC: what the readout is worked out from.</summary>
public sealed record Signal
{
    public int SourceRate { get; set; }
    /// <summary>As stored (32 for a float file too).</summary>
    public int? SourceBits { get; set; }
    /// <summary>
    /// PCM with more significant bits than the engine's 24 carry: the lowest are cut. Not a
    /// 32-bit float file, nor 24-bit audio padded out to 32. Can settle after the start: see
    /// <see cref="Signals.Now"/>. (Missing from an older engine: false.)
    /// </summary>
    public bool SourceTruncated { get; set; }
    /// <summary>A float file: when cut, rounded to a grid far finer than hearing, not shorn of a byte.</summary>
    public bool SourceFloat { get; set; }
    /// <summary>What a cut source is cut to: the fewest bits a step on the way holds (older engine: null, 24).</summary>
    public int? SourceKeptBits { get; set; }
    /// <summary>f64 on the Rust side ("96000.0").</summary>
    public double DeviceRate { get; set; }
    public int? DacBits { get; set; }
    public bool DacFloat { get; set; }
    public bool IntegerMode { get; set; }
    /// <summary>WASAPI exclusive mode: no Windows mixer between the player and the DAC.</summary>
    public bool Exclusive { get; set; }
    public string Transport { get; set; } = "";
    public bool Resampled { get; set; }
    public string? Eq { get; set; }
    public bool EqLinear { get; set; }
    /// <summary>The name of the impulse response convolved with.</summary>
    public string? Convolution { get; set; }
    public Crossfeed? Crossfeed { get; set; }
    public bool SourceLossy { get; set; }
    /// <summary>What the source is where its file's type doesn't say it ("DTS-CD"); null = what the type says.</summary>
    public string? SourceFormat { get; set; }
    public double? HeadroomDb { get; set; }
    public bool HeadroomMeasured { get; set; }
    public double? RestoreFromHz { get; set; }
    public double? LevelDb { get; set; }
    public LevelBasis? LevelBasis { get; set; }
    public bool LevelLimited { get; set; }
    /// <summary>The file's 1-bit rate (Hz) when it is DSD.</summary>
    public int? DsdRate { get; set; }
    public bool Dop { get; set; }
    public DsdNote? DsdNote { get; set; }
    /// <summary>The source's channels as the engine names them: "Stereo", "Mono", "5.1", "10 ch".</summary>
    public string Layout { get; set; } = "Stereo";
    public Downmix? Downmix { get; set; }
    public UpsampleFilter? UpsampleFilter { get; set; }
    public int? UpsampleTaps { get; set; }
    public int? DsdOut { get; set; }
    public int? DsdOutOrder { get; set; }
    public DsdOutNote? DsdOutNote { get; set; }
    public bool BitPerfect { get; set; }
}

/// <summary>The track the core plays (<c>now_playing</c>, <c>play_file</c>).</summary>
public sealed record NowPlaying
{
    public required string Path { get; set; }
    public required string Title { get; set; }
    public string? Artist { get; set; }
    public string? Album { get; set; }
    public string? Year { get; set; }
    /// <summary>The track's own artwork as a <c>data:</c> URL (the core's answer), or a <c>file:</c> URL.</summary>
    public string? Cover { get; set; }
    public int Channels { get; set; } = 2;
    public double Duration { get; set; }
    public string DeviceName { get; set; } = "";
    public required Signal Signal { get; set; }
    /// <summary>The status <c>nowRev</c> this track started as.</summary>
    public long Rev { get; set; }
}

/// <summary>An engine error as a code with parameters (hifi_engine::UserError). Every field is optional; <see cref="Code"/> says which apply.</summary>
public sealed record EngineError
{
    public required string Code { get; set; }
    public string? Detail { get; set; }
    public string? Message { get; set; }
    public string? Service { get; set; }
    public string? Device { get; set; }
    /// <summary>The media server or computer of a network error (networkLogin, networkUnreachable): a host, a server's id or name.</summary>
    public string? Server { get; set; }
    public string? Name { get; set; }
    public string? Dsd { get; set; }
    public double? Khz { get; set; }
    public double? Current { get; set; }
    public double? From { get; set; }
    public double? To { get; set; }
    public int? Channels { get; set; }
    public double? Seconds { get; set; }
}

/// <summary>The track the queue couldn't go on to, and why.</summary>
public sealed record AdvanceError
{
    public required string Name { get; set; }
    public required EngineError Error { get; set; }
}

/// <summary>A change of upsampling filter the core made by itself (the processor couldn't keep up).</summary>
public sealed record FilterStep
{
    public long Seq { get; set; }
    public UpsampleFilter? Filter { get; set; }
    public int? Taps { get; set; }
    public string DeviceKey { get; set; } = "";
}

/// <summary>The same for the DSD output.</summary>
public sealed record DsdStep
{
    public long Seq { get; set; }
    public int? DsdOut { get; set; }
    public int? Order { get; set; }
    public string DeviceKey { get; set; } = "";
}

/// <summary>The gain the track heard now plays at (volume levelling or peak headroom).</summary>
public sealed record Level
{
    public double Db { get; set; }
    public LevelBasis Basis { get; set; }
    public bool Limited { get; set; }
}

/// <summary>The player's state (<c>status</c>), polled while the app can be seen.</summary>
public sealed record Status
{
    public bool Active { get; set; }
    public double Position { get; set; }
    public double Duration { get; set; }
    public bool Paused { get; set; }
    public bool Finished { get; set; }
    public double? PeakDb { get; set; }
    public long Underruns { get; set; }
    public bool Buffering { get; set; }
    public double Buffered { get; set; }
    public EngineError? Error { get; set; }
    public int? QueueIndex { get; set; }
    public long NowRev { get; set; }
    public AdvanceError? AdvanceError { get; set; }
    /// <summary>iOS's system volume (0 to 1); always null on Windows.</summary>
    public double? SystemVolume { get; set; }
    /// <summary>The processing's share of one core (0 until measured); null on the direct path.</summary>
    public double? Load { get; set; }
    public FilterStep? FilterStep { get; set; }
    public DsdStep? DsdStep { get; set; }
    public bool Crossfading { get; set; }
    /// <summary>The player's software volume below 100, in dB (Android's USB driver); null elsewhere.</summary>
    public double? VolumeDb { get; set; }
    public Level? Level { get; set; }
    /// <summary>
    /// The signal's <c>bitPerfect</c> and <c>sourceTruncated</c> as they are now (see
    /// <see cref="Signals.Now"/>); null when nothing plays or the track heard isn't
    /// <c>now_playing</c>'s yet.
    /// </summary>
    public bool? BitPerfect { get; set; }
    public bool? SourceTruncated { get; set; }
    /// <summary>The sleep timer; null: none is set.</summary>
    public SleepTimer? Sleep { get; set; }

    /// <summary>Something is loaded and not over: what the readout and the meters show.</summary>
    [JsonIgnore]
    public bool HasLiveSignal => Active && !Finished;
}

/// <summary>What the listener marked on a track: the heart, and stars when ratings are on.</summary>
public sealed record Mark
{
    public bool Fav { get; set; }
    public int Rating { get; set; }
    /// <summary>When (seconds since 1970).</summary>
    public long At { get; set; }
}

public sealed record AlbumMark
{
    public long At { get; set; }
}

/// <summary>Everything marked (<c>marks</c>): <see cref="Rev"/> moves on every change.</summary>
public sealed record Marks
{
    public long Rev { get; set; }
    public IReadOnlyDictionary<string, Mark> Tracks { get; set; } = new Dictionary<string, Mark>();
    public IReadOnlyDictionary<string, AlbumMark> Albums { get; set; } = new Dictionary<string, AlbumMark>();
}

/// <summary>
/// A command from the phone remote or the local API (the <c>remote</c> event, api.ts's
/// <c>RemoteCommand</c>), carried out by the player like its own keys. <see cref="Kind"/>:
/// toggle, next, prev, pause, resume, stop; shuffle (<see cref="On"/>, or flip), repeat
/// (<see cref="Mode"/>, or the next one), seek (<see cref="Secs"/>), jump (<see cref="Index"/>),
/// play and enqueue (<see cref="Paths"/>, <see cref="Index"/>).
/// </summary>
public sealed record RemoteCommand
{
    public required string Kind { get; set; }
    public bool? On { get; set; }
    public RepeatMode? Mode { get; set; }
    public double? Secs { get; set; }
    public int? Index { get; set; }
    public IReadOnlyList<string>? Paths { get; set; }
}

/// <summary>
/// A file to queue (<c>expand_paths</c>): what dropped or opened files and folders come to, in
/// the order they play. A track of an album ripped to one file is its CUE sheet's (its path ends
/// in <c>#cue:</c>), with the title and artist the sheet gives it; anything else has none here
/// (the queue names it by its file until it plays).
/// </summary>
public sealed record ExpandedFile
{
    public required string Path { get; set; }
    public string? Title { get; set; }
    public string? Artist { get; set; }
}

/// <summary>A line of a song's lyrics; <see cref="Time"/> (seconds) is null for lyrics not timed to the music.</summary>
public sealed record LyricsLine
{
    public double? Time { get; set; }
    /// <summary>Empty: an instrumental break.</summary>
    public string Text { get; set; } = "";
}

/// <summary>A track's lyrics (<c>lyrics</c>): from an .lrc file beside it, its tags, or LRCLIB.</summary>
public sealed record Lyrics
{
    public IReadOnlyList<LyricsLine> Lines { get; set; } = [];
    public bool Synced { get; set; }
    /// <summary>"sidecar" | "embedded" | "online"</summary>
    public string Source { get; set; } = "";
}
