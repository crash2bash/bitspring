using System.Text.Json;
using System.Text.Json.Nodes;
using BitSpring.Core;

namespace BitSpring.Model;

/// <summary>What the stand-in core plays.</summary>
public enum FakeScene
{
    /// <summary>A 192 kHz/24-bit FLAC to the FiiO Q7, WASAPI exclusive, untouched: 192 kHz/32-bit at the DAC.</summary>
    BitPerfect,

    /// <summary>A 44.1 kHz/16-bit FLAC upsampled to 176.4 kHz with the linear-phase filter, 64k taps.</summary>
    Processing,

    /// <summary>Nothing queued, nothing loaded: the app's first start.</summary>
    Empty,

    /// <summary>The bit-perfect scene a moment after the DAC was pulled out: the track stopped, with the core's error.</summary>
    Unplugged,

    /// <summary>The bit-perfect scene while the library scans (1,410 of 2,190), a folder skipped, three files unreadable.</summary>
    Scanning,

    /// <summary>The bit-perfect scene with a report of an earlier run's error waiting to be read.</summary>
    Crash,
}

/// <summary>
/// A stand-in for the Rust core, for designing the screens and for tests: the commands the player
/// and the title bar use, answered from a small invented state (the Halvorsen Quartet's "Strings
/// in Winter", four movements, on a FiiO Q7), as the JSON the core would send. Nothing is opened,
/// read or played. The track plays on as time passes (the position runs, the meters move, the
/// queue goes on to the next movement at the end of one), so a screen bound to a
/// <see cref="PlayerStore"/> over it looks alive.
/// </summary>
/// <remarks>
/// Every call answers at once, on the caller's thread, under one lock: with
/// <see cref="InlineDispatcher"/> a store's work runs start to end inside the call that started
/// it, which is what makes the tests over it plain. Commands it doesn't know fail as the core's
/// do (<see cref="CoreException"/>, code "other").
/// </remarks>
public sealed partial class FakeBackend : IBackend
{
    /// <summary>The FiiO Q7's uid, as Windows names an output (the endpoint id).</summary>
    public const string Q7 = "{0.0.0.00000000}.{6f3a1d52-8c4e-4b17-9e2a-d05b7c13f6a8}";

    /// <summary>The built-in speakers' uid.</summary>
    public const string Speakers = "{0.0.0.00000000}.{2b9e4c07-51d3-4a6f-8b02-7e6d1f9a3c54}";

    /// <summary>Bluetooth headphones' uid: 48 kHz through the Windows mixer only.</summary>
    public const string Headphones = "{0.0.0.00000000}.{9d41b7e2-6c03-4f58-a1e9-3b7c58d20f16}";

    /// <summary>A network player's uid (UPnP), found only when the outputs are looked for.</summary>
    public const string LivingRoom = "upnp:uuid:5f1c2a7e-0b8d-4e3a-9c61-2d4f7a8b9e10";

    private static readonly ModelJson Json = ModelJson.Default;

    /// <summary>
    /// The album's artwork: the design mock's (apps/apple/.../DemoCovers, linked into the output
    /// by the project), as a <c>file:</c> URL the way the core gives a cover beside a track; null
    /// where the file isn't there (the screens then show the empty cover).
    /// </summary>
    public static readonly string? AlbumCover = CoverUrl(Path.Join(AppContext.BaseDirectory, "DemoCovers", "strings-in-winter-design.jpg"));

    private static readonly IReadOnlyList<Device> DeviceList =
    [
        new Device
        {
            Uid = Q7,
            Key = Q7,
            Name = "FiiO Q7",
            Transport = "Usb",
            Rates = [44100, 48000, 88200, 96000, 176400, 192000, 352800, 384000, 705600, 768000],
            NominalRate = 48000,
            BitPerfectCapable = true,
            // (768 kHz carries DSD256 as DoP at most.)
            MaxDop = 256,
        },
        new Device
        {
            Uid = Speakers,
            Key = Speakers,
            Name = "Speakers (Realtek(R) Audio)",
            Transport = "BuiltIn",
            Rates = [44100, 48000],
            NominalRate = 48000,
            IsDefault = true,
        },
        new Device
        {
            Uid = Headphones,
            Key = Headphones,
            Name = "Headphones (WH-1000XM5)",
            Transport = "Bluetooth",
            Rates = [48000],
            NominalRate = 48000,
        },
        new Device
        {
            Uid = LivingRoom,
            Key = LivingRoom,
            Name = "Living Room",
            Transport = "Network",
            Rates = [44100, 48000, 88200, 96000, 176400, 192000],
            NominalRate = 48000,
            BitPerfectCapable = true,
            Network = true,
            Model = "WiiM Pro",
            Protocol = "UPnP",
        },
    ];

    private readonly Lock gate = new();
    private readonly EventHub hub = new();
    private readonly TimeProvider time;
    private readonly Random jitter = new(1959);
    private readonly Track[] tracks;

    private List<string> queue;
    private int index;
    private long nowRev = 1;
    /// <summary>As the core's <c>PlayGenerations</c>: the newest numbered start seen, and the number a stop, the channel check or a blind test took the player at.</summary>
    private long playSeen, playBarrier;
    private bool active = true;
    private bool paused;
    private bool finished;
    private bool exclusive = true;
    private string device = Q7;
    /// <summary>The position at <see cref="since"/>; it runs on from there while playing.</summary>
    private double position = 77;
    private long since;
    private RepeatMode repeat = RepeatMode.Off;
    private readonly Dictionary<string, DspSettings> dsp = [];
    /// <summary>The outputs (settings keys) in Bit-perfect mode: their processing and EQ are passed by, kept as they are.</summary>
    private HashSet<string> bitPerfect = [];
    private readonly Dictionary<string, Mark> marks = [];
    private readonly Dictionary<string, AlbumMark> albumMarks = [];
    private long marksRev = 1;
    /// <summary>The output's failure, as the core reports it while the track waits for Play (the DAC pulled out).</summary>
    private EngineError? outputError;
    /// <summary>The channel check playing in place of the queue's track (three seconds of tones).</summary>
    private Track? test;
    private FilterStep? filterStep;
    private DsdStep? dsdStep;
    private long steps;
    /// <summary>The Q7 has no volume of its own: the player's, in percent. The network player's is its own.</summary>
    private readonly Dictionary<string, OutputVolume> volumes = new()
    {
        [Q7] = new OutputVolume { Level = 100, Kind = "software" },
        [LivingRoom] = new OutputVolume { Level = 40, Kind = "device" },
    };
    private int remoteKey = 1;
    /// <summary>The sleep timer: when its minutes are over (a timestamp of <see cref="time"/>), or set to the end of the track.</summary>
    private long? sleepAt;
    private bool sleepAfterTrack;

    /// <summary>
    /// The stand-in, playing the first movement 1:17 in, in <paramref name="scene"/> (with
    /// <see cref="FakeScene.Empty"/>, nothing). <paramref name="time"/>: the clock the position
    /// runs by (the system's unless a test gives its own).
    /// </summary>
    public FakeBackend(FakeScene scene = FakeScene.BitPerfect, TimeProvider? time = null)
    {
        Scene = scene;
        this.time = time ?? TimeProvider.System;
        since = this.time.GetTimestamp();
        (int rate, int bits) = scene == FakeScene.Processing ? (44100, 16) : (192000, 24);
        tracks =
        [
            new(FakeLibrary.PlayerAlbum[0], "I. Allegro", 251, rate, bits),
            new(FakeLibrary.PlayerAlbum[1], "II. Adagio", 438, rate, bits),
            new(FakeLibrary.PlayerAlbum[2], "III. Scherzo", 302, rate, bits),
            new(FakeLibrary.PlayerAlbum[3], "IV. Finale", 400, rate, bits),
        ];
        Library = scene switch
        {
            FakeScene.Empty => new FakeLibrary(folders: []),
            FakeScene.Scanning => new FakeLibrary(skipped: [FakeLibrary.Podcasts]) { Scanning = [1410, 2190], Failed = 3 },
            _ => new FakeLibrary(),
        };
        queue = scene == FakeScene.Empty ? [] : [.. tracks.Select(t => t.Path)];
        active = scene != FakeScene.Empty;
        dsp[Q7] = DspOfScene(scene);
        // The design's presets kept, off on the Q7 (it plays bit-perfect); none on a first start.
        eq = scene == FakeScene.Empty ? new FakeEq() : new FakeEq(FakeEq.Design(Q7, playingOn: false));
        crash = scene == FakeScene.Crash ? DemoCrash : null;
        if (scene == FakeScene.Unplugged)
        {
            Unplug();
        }
    }

    public FakeScene Scene { get; }

    /// <summary>How much of the library volume levelling has measured (812 of 1,026, as the mock says): change it under <see cref="Change"/>.</summary>
    public LoudnessStatus Loudness { get; set; } = new() { Analysed = 812, Tracks = 1026 };

    /// <summary>The phone remote: off, as on a first start. Switched on, it "listens" at a made-up address.</summary>
    public bool RemoteOn { get; private set; }

    /// <summary>
    /// The processor couldn't keep up: the stand-in moves the picked output to a cheaper filter, as
    /// the core does, and says so in its status.
    /// </summary>
    public void StepFilter(UpsampleFilter? filter, int? taps)
    {
        lock (gate)
        {
            var cur = dsp.GetValueOrDefault(device) ?? DspSettings.Defaults;
            dsp[device] = cur with { UpsampleFilter = filter, UpsampleTaps = taps ?? cur.UpsampleTaps };
            filterStep = new FilterStep { Seq = ++steps, Filter = filter, Taps = taps, DeviceKey = device };
        }
    }

    /// <summary>The same for the DSD output: a lower rate, the lighter modulator, or none (<paramref name="dsdOut"/> null).</summary>
    public void StepDsd(int? dsdOut, int? order)
    {
        lock (gate)
        {
            var cur = dsp.GetValueOrDefault(device) ?? DspSettings.Defaults;
            dsp[device] = cur with { DsdOut = dsdOut, DsdOrder = order ?? cur.DsdOrder };
            dsdStep = new DsdStep { Seq = ++steps, DsdOut = dsdOut, Order = order, DeviceKey = device };
        }
    }

    /// <summary>The library it answers the <c>library_*</c> commands from (change it under <see cref="Change"/>).</summary>
    public FakeLibrary Library { get; }

    /// <summary>Changes the stand-in's state (its library) as the core's own work would, between commands.</summary>
    public void Change(Action<FakeBackend> change)
    {
        lock (gate)
        {
            change(this);
        }
    }

    /// <summary>The commands asked, in order, with their arguments' JSON: what a test checks was sent.</summary>
    public List<(string Command, string Args)> Asked { get; } = [];

    /// <summary>How many tracks were started (<c>play_file</c>): none, for a start that must stay silent.</summary>
    public int Plays { get; private set; }

    /// <summary>The status says two tracks cross into each other now, until the next start (a test sets it).</summary>
    public bool Crossfading { get; set; }

    /// <summary>The status says the source's lowest bits are cut at the output, until the next start (a test sets it).</summary>
    public bool Truncating { get; set; }

    /// <summary>
    /// What <c>expand_paths</c> turns a path into: a folder's audio files in order, or an album
    /// ripped to one file as its CUE sheet's tracks. A path not here is itself when it names an
    /// audio file, else nothing (the stand-in reads no disk).
    /// </summary>
    public Dictionary<string, IReadOnlyList<ExpandedFile>> Expansions { get; } = [];

    /// <summary>The DAC pulled out: what plays stops, paused, and the status carries the core's error until Play.</summary>
    public void Unplug()
    {
        lock (gate)
        {
            RunClock();
            paused = active;
            outputError = new EngineError { Code = "deviceUnplugged" };
        }
    }

    /// <summary>The outputs not listed now (their uids), as if pulled out.</summary>
    private HashSet<string> Away { get; set; } = [];

    /// <summary>Outputs that are listed and won't open (another app has them): a test sets it.</summary>
    public HashSet<string> WontOpen { get; } = [];

    /// <summary>
    /// From now on the outputs <paramref name="away"/> aren't listed, announced as the core does:
    /// <paramref name="arrived"/> were plugged in.
    /// </summary>
    public void SetOutputsAway(IEnumerable<string> away, params string[] arrived)
    {
        lock (gate)
        {
            Away = [.. away];
        }
        Announce("outputs", $$"""{"arrived":[{{string.Join(",", arrived.Select(uid => $"\"{uid}\""))}}]}""");
    }

    /// <summary>The queue the stand-in plays from: hand it to <see cref="PlayerStore.AdoptQueue"/> with <see cref="StartIndex"/>.</summary>
    public IReadOnlyList<string> SampleQueue => [.. tracks.Select(t => t.Path)];

    /// <summary>The entry playing at the start.</summary>
    public int StartIndex => 0;

    /// <summary>The queue's lengths (the library's, in the app): for <see cref="PlayerStore.RememberDurations"/>.</summary>
    public IEnumerable<KeyValuePair<string, double>> SampleDurations => tracks.Select(t => KeyValuePair.Create(t.Path, t.Duration));

    /// <summary>
    /// The UI settings that go with the scene: the Q7 picked, exclusive mode, and its processing
    /// (upsampling in <see cref="FakeScene.Processing"/>; the lossy corrections off, so the
    /// Enhancers key reads "off" in <see cref="FakeScene.BitPerfect"/>). For
    /// <c>new UiSettings(fake.UiSettingsValues())</c>.
    /// </summary>
    public JsonObject UiSettingsValues()
    {
        var entry = new DspEntry { Name = "FiiO Q7", Settings = DspOfScene(Scene) };
        return new JsonObject
        {
            ["device"] = Q7,
            ["exclusive"] = true,
            ["dspByDevice"] = new JsonObject { [Q7] = JsonSerializer.SerializeToNode(entry, Json.DspEntry) },
        };
    }

    /// <summary>Sends event <paramref name="name"/> to the subscribers, as the core would (<c>player</c>, <c>marks</c>, <c>remote</c>).</summary>
    public void Announce(string name, string payloadJson = "null") => hub.Send(new CoreEvent(name, payloadJson));

    public IDisposable Subscribe(Action<CoreEvent> onEvent) => hub.Subscribe(onEvent);

    public Task<byte[]> InvokeAsync(string command, string? argsJson = null)
    {
        try
        {
            using var args = JsonDocument.Parse(argsJson ?? "{}");
            lock (gate)
            {
                Asked.Add((command, argsJson ?? "{}"));
                if (HangingInstall(command) is { } hanging)
                {
                    return hanging;
                }
                return Task.FromResult(Answer(command, args.RootElement));
            }
        }
        catch (Exception e) when (e is CoreException or JsonException or KeyNotFoundException or InvalidOperationException)
        {
            return Task.FromException<byte[]>(e as CoreException ?? CoreException.Other($"{command}: {e.Message}"));
        }
    }

    private static DspSettings DspOfScene(FakeScene scene) => scene == FakeScene.Processing
        ? DspSettings.Defaults with { UpsampleKhz = 192, UpsampleFilter = UpsampleFilter.Linear, UpsampleTaps = 65536, Headroom = false }
        : DspSettings.Defaults with { Headroom = false };

    private byte[] Answer(string command, JsonElement args)
    {
        RunClock();
        if (refused.Contains(command))
        {
            throw CoreException.Other($"{command} refused");
        }
        switch (command)
        {
            case "status":
                return JsonSerializer.SerializeToUtf8Bytes(StatusNow(), Json.Status);
            case "now_playing":
                return JsonSerializer.SerializeToUtf8Bytes(NowPlayingNow(), Json.NowPlaying);
            case "list_devices":
                // The network player answers only when looked for (the picker open, or picked).
                bool search = args.TryGetProperty("search", out var s) && s.ValueKind == JsonValueKind.True;
                return JsonSerializer.SerializeToUtf8Bytes([.. DeviceList.Where(d => (search || !d.Network) && !Away.Contains(d.Uid))], Json.ListDevice);
            case "system_locales":
                return JsonSerializer.SerializeToUtf8Bytes(["en-US"], Json.ListString);
            case "meter":
                return JsonSerializer.SerializeToUtf8Bytes(Meter(), Json.ListDouble);
            case "set_queue":
                queue = [.. args.GetProperty("paths").EnumerateArray().Select(p => p.GetString() ?? "")];
                if (args.TryGetProperty("index", out var at) && at.ValueKind == JsonValueKind.Number)
                {
                    index = at.GetInt32();
                }
                return Null;
            case "play_file":
                return JsonSerializer.SerializeToUtf8Bytes(Play(args), Json.NowPlaying);
            case "set_paused":
                paused = active && args.GetProperty("paused").GetBoolean();
                // (Play on an output that failed starts the track there anew, as the core's does.)
                if (!paused)
                {
                    outputError = null;
                }
                return Null;
            case "expand_paths":
                return JsonSerializer.SerializeToUtf8Bytes(Expand(args.GetProperty("paths")), Json.ListExpandedFile);
            case "seek":
                position = Math.Clamp(args.GetProperty("seconds").GetDouble(), 0, Current.Duration);
                return Null;
            case "stop":
                TakePlayer(args);
                test = null;
                active = false;
                paused = false;
                finished = false;
                position = 0;
                nowRev++;
                // (That track is gone; a timer by the clock goes on.)
                sleepAfterTrack = false;
                return Null;
            case "set_play_modes":
                repeat = args.GetProperty("repeat").GetString() switch
                {
                    "all" => RepeatMode.All,
                    "one" => RepeatMode.One,
                    _ => RepeatMode.Off,
                };
                return Null;
            case "set_fades" or "set_crossfade":
                return Null;
            case "set_sleep_timer":
                sleepAfterTrack = args.TryGetProperty("endOfTrack", out var end) && end.ValueKind == JsonValueKind.True;
                sleepAt = !sleepAfterTrack && args.TryGetProperty("minutes", out var minutes) && minutes.ValueKind == JsonValueKind.Number && minutes.GetInt32() > 0
                    ? time.GetTimestamp() + minutes.GetInt32() * 60 * time.TimestampFrequency
                    : null;
                return Null;
            case "set_bit_perfect_outputs":
                return SetBitPerfect(args);
            case "store_reads":
                return JsonSerializer.SerializeToUtf8Bytes(StoreReads(args.GetProperty("name").GetString() ?? "", args.GetProperty("text").GetString() ?? ""), Json.Boolean);
            case "output_volume":
                return JsonSerializer.SerializeToUtf8Bytes(volumes.GetValueOrDefault(args.GetProperty("uid").GetString() ?? ""), Json.OutputVolume);
            case "set_output_volume":
                string volumeOf = args.GetProperty("uid").GetString() ?? "";
                if (volumes.TryGetValue(volumeOf, out var volume))
                {
                    volumes[volumeOf] = volume with { Level = Math.Clamp(args.GetProperty("volume").GetInt32(), 0, 100) };
                }
                return Null;
            case "channel_test":
                TakePlayer(args);
                return JsonSerializer.SerializeToUtf8Bytes(ChannelTest(args), Json.Signal);
            case "loudness_status":
                return JsonSerializer.SerializeToUtf8Bytes(Loudness, Json.LoudnessStatus);
            case "loudness_analyze":
                Loudness = Loudness with { Running = args.GetProperty("start").GetBoolean() ? [Loudness.Analysed, Loudness.Tracks] : null };
                return Null;
            case "loudness_write_tags":
                Loudness = args.GetProperty("start").GetBoolean()
                    ? Loudness with { Tagged = [Loudness.Untagged, 0], Untagged = 0 }
                    : Loudness with { Tagging = null };
                return Null;
            case "remote_status":
                return JsonSerializer.SerializeToUtf8Bytes(RemoteNow(), Json.RemoteStatus);
            case "remote_enable":
                RemoteOn = args.GetProperty("enabled").GetBoolean();
                return JsonSerializer.SerializeToUtf8Bytes(RemoteNow(), Json.RemoteStatus);
            case "remote_new_address":
                remoteKey++;
                return JsonSerializer.SerializeToUtf8Bytes(RemoteNow(), Json.RemoteStatus);
            case "set_dsp":
                return JsonSerializer.SerializeToUtf8Bytes(SetDsp(args), Json.DspResult);
            case "eq_state" or "eq_adopt" or "eq_save" or "eq_delete" or "eq_set_bypass" or "eq_bind_device" or "eq_import_file"
                or "eq_import_text" or "eq_headphones" or "eq_add_headphone" or "eq_catalog" or "eq_add_catalog" or "eq_export"
                or "eq_export_text" or "eq_suggest":
                return EqAnswer(command, args);
            case "marks":
                return JsonSerializer.SerializeToUtf8Bytes(new Marks { Rev = marksRev, Tracks = new Dictionary<string, Mark>(marks), Albums = new Dictionary<string, AlbumMark>(albumMarks) }, Json.Marks);
            case "mark_album":
                return MarkAlbum(args);
            case "library_status":
                return JsonSerializer.SerializeToUtf8Bytes(Library.Status(), Json.LibraryStatus);
            case "library_albums":
                return JsonSerializer.SerializeToUtf8Bytes(Library.Albums, Json.ListAlbum);
            case "library_tracks":
                return JsonSerializer.SerializeToUtf8Bytes(Library.Tracks, Json.ListLibTrack);
            case "library_subfolders":
                return JsonSerializer.SerializeToUtf8Bytes(Library.Subfolders(args.TryGetProperty("path", out var under) && under.ValueKind == JsonValueKind.String ? under.GetString() : null), Json.ListLibrarySubfolder);
            case "library_add_folder":
                Library.Add(args.GetProperty("path").GetString() ?? "");
                return JsonSerializer.SerializeToUtf8Bytes(Library.Status(), Json.LibraryStatus);
            case "library_remove_folder":
                Library.Remove(args.GetProperty("path").GetString() ?? "");
                return JsonSerializer.SerializeToUtf8Bytes(Library.Status(), Json.LibraryStatus);
            case "library_skip_folder":
                Library.Skip(args.GetProperty("path").GetString() ?? "");
                return JsonSerializer.SerializeToUtf8Bytes(Library.Status(), Json.LibraryStatus);
            case "library_unskip_folder":
                Library.Unskip(args.GetProperty("path").GetString() ?? "");
                return JsonSerializer.SerializeToUtf8Bytes(Library.Status(), Json.LibraryStatus);
            case "library_rescan":
                Library.Rescan();
                return JsonSerializer.SerializeToUtf8Bytes(Library.Status(), Json.LibraryStatus);
            case "cover_path":
                return JsonSerializer.SerializeToUtf8Bytes(Library.CoverFile(args.GetProperty("id").GetString() ?? ""), Json.String);
            case "dynamics":
                return JsonSerializer.SerializeToUtf8Bytes(Dynamics(args), Json.DynamicsUpdate);
            case "mark_favorite":
                return MarkFavorite(args);
            case "mark_rating":
                return MarkRating(args);
            case "lyrics":
                return JsonSerializer.SerializeToUtf8Bytes(LyricsOf(args.GetProperty("path").GetString(), args.TryGetProperty("online", out var online) && online.GetBoolean()), Json.Lyrics);
            default:
                return MoreAnswer(command, args) ?? throw CoreException.Other($"unknown command {command}");
        }
    }

    private static byte[] Null => "null"u8.ToArray();

    private Track Current => test ?? TrackOf(queue.ElementAtOrDefault(index) ?? tracks[0].Path);

    /// <summary>A track of the album, or one made up for any other path (a test's, a file dropped in).</summary>
    private Track TrackOf(string path) =>
        tracks.FirstOrDefault(t => t.Path == path) ?? new Track(path, Format.TrackName(path), 240, 44100, 16);

    private bool Running => active && !paused && !finished;

    /// <summary>The position runs on to now; the sleep timer pauses what plays when its time comes.</summary>
    private void RunClock()
    {
        long now = time.GetTimestamp();
        if (sleepAt is long due && due <= now)
        {
            RunTo(Math.Max(due, since));
            paused = paused || Running;
            sleepAt = null;
        }
        RunTo(now);
    }

    /// <summary>The position runs on to <paramref name="now"/>; at the end of a track the queue goes on as the core's does.</summary>
    private void RunTo(long now)
    {
        if (Running)
        {
            position += time.GetElapsedTime(since, now).TotalSeconds;
        }
        since = now;
        // The channel check ends by itself, the queue's track not loaded again.
        if (test is not null && Running && position >= test.Duration)
        {
            position = test.Duration;
            active = false;
            finished = true;
            nowRev++;
            return;
        }
        while (Running && test is null && position >= Current.Duration)
        {
            double over = position - Current.Duration;
            // The sleep timer set to this track's end: what follows waits at its start.
            if (sleepAfterTrack)
            {
                sleepAfterTrack = false;
                over = 0;
                paused = true;
            }
            if (repeat == RepeatMode.One)
            {
                position = over;
            }
            else if (index + 1 < queue.Count || (repeat == RepeatMode.All && queue.Count > 0))
            {
                index = (index + 1) % queue.Count;
                position = over;
            }
            else
            {
                // The end of the queue: the last track stays loaded, finished.
                position = Current.Duration;
                active = false;
                finished = true;
                paused = false;
                break;
            }
            nowRev++;
        }
    }

    private Status StatusNow() => new()
    {
        Active = active,
        Position = position,
        Duration = active || finished ? Current.Duration : 0,
        Paused = paused,
        Finished = finished,
        Error = outputError,
        PeakDb = Running ? -3.2 : null,
        QueueIndex = active || finished ? index : null,
        NowRev = nowRev,
        Load = SignalOf(Current).BitPerfect ? null : 0.07,
        FilterStep = filterStep,
        DsdStep = dsdStep,
        Crossfading = Crossfading,
        BitPerfect = Truncating ? false : null,
        SourceTruncated = Truncating ? true : null,
        Sleep = SleepNow(),
    };

    /// <summary>The sleep timer as the core says it: its end on the clock, and how long that is from now.</summary>
    private SleepTimer? SleepNow()
    {
        if (sleepAt is not long at)
        {
            return sleepAfterTrack ? new SleepTimer() : null;
        }
        return new SleepTimer
        {
            EndsAt = (long)time.GetElapsedTime(0, at).TotalMilliseconds,
            LeftMs = (long)time.GetElapsedTime(time.GetTimestamp(), at).TotalMilliseconds,
        };
    }

    private NowPlaying? NowPlayingNow() => active || finished ? NowOf(Current) : null;

    private NowPlaying NowOf(Track track) => new()
    {
        Path = track.Path,
        Title = track.Title,
        Artist = "Halvorsen Quartet",
        Album = "Strings in Winter",
        Year = "2021",
        Cover = tracks.Contains(track) ? AlbumCover : null,
        Duration = track.Duration,
        DeviceName = DeviceList.First(d => d.Uid == device).Name,
        Signal = SignalOf(track),
        Rev = nowRev,
    };

    /// <summary>The signal path the real core would report for <paramref name="track"/> on the output and processing as they stand.</summary>
    private Signal SignalOf(Track track)
    {
        var output = DeviceList.First(d => d.Uid == device);
        // (Bit-perfect mode: everything off, as the core plays it, whatever is kept.)
        bool mode = bitPerfect.Contains(output.Key);
        var settings = mode ? DspSettings.Defaults with { Headroom = false } : dsp.GetValueOrDefault(device) ?? DspSettings.Defaults;
        double rate = !exclusive ? output.NominalRate
            : settings.UpsampleKhz is double khz ? FamilyRate(track.Rate, khz * 1000)
            : track.Rate;
        bool resampled = rate != track.Rate;
        int? dsdOut = exclusive ? settings.DsdOut : null;
        // The EQ that plays on the output (none during the channel check, which goes past it).
        var eqPreset = track == test || mode ? null : eq.State.Preset(eq.State.PlayingId(output.Key))?.Preset;
        string? convolution = settings.Convolution is { } ir ? System.IO.Path.GetFileName(ir) : null;
        bool processed = resampled || dsdOut is not null || settings.Crossfeed is not null || eqPreset is not null || convolution is not null;
        return new Signal
        {
            Eq = eqPreset?.Name,
            EqLinear = eqPreset?.Phase == EqPhase.Linear,
            Convolution = convolution,
            SourceRate = track.Rate,
            SourceBits = track.Bits,
            DeviceRate = rate,
            DacBits = 32,
            IntegerMode = exclusive,
            DacFloat = !exclusive,
            Exclusive = exclusive,
            Transport = output.Transport,
            Resampled = resampled,
            UpsampleFilter = resampled ? settings.UpsampleFilter : null,
            UpsampleTaps = resampled && settings.UpsampleFilter is not null ? settings.UpsampleTaps : null,
            Crossfeed = settings.Crossfeed,
            DsdOut = dsdOut,
            DsdOutOrder = dsdOut is null ? null : settings.DsdOrder,
            Dop = dsdOut is not null,
            BitPerfect = exclusive && !processed,
        };
    }

    /// <summary>The channel check on output <c>deviceUid</c>: what plays stops, three seconds of tones follow, at 48 kHz.</summary>
    private Signal ChannelTest(JsonElement args)
    {
        string uid = args.GetProperty("deviceUid").GetString() ?? "";
        if (DeviceList.All(d => d.Uid != uid))
        {
            throw CoreException.Other("channel_test: no such output");
        }
        device = uid;
        test = new Track("", "test", 3, 48000, 24);
        active = true;
        paused = false;
        finished = false;
        position = 0;
        nowRev++;
        return SignalOf(test) with { BitPerfect = false };
    }

    private RemoteStatus RemoteNow() => RemoteOn
        ? new RemoteStatus { Enabled = true, Url = $"http://192.168.1.20:7313/k/7Fq2{remoteKey}xR9mWb4", Qr = QrCode.Picture() }
        : new RemoteStatus();

    /// <summary>The highest rate of the source's family (44.1 or 48 kHz times a power of two) up to <paramref name="target"/>, as the core upsamples.</summary>
    private static double FamilyRate(int source, double target)
    {
        double rate = source % 44100 == 0 ? 44100 : 48000;
        while (rate * 2 <= target)
        {
            rate *= 2;
        }
        return Math.Max(rate, source);
    }

    /// <summary>
    /// Command <paramref name="command"/> heard but not done yet (a file slow to open): the core
    /// notes a numbered start, or a stop, check or test, as it arrives, before its slow part.
    /// </summary>
    public void Arrived(string command, string? argsJson)
    {
        using var args = JsonDocument.Parse(argsJson ?? "{}");
        lock (gate)
        {
            if (command == "play_file" && args.RootElement.TryGetProperty("generation", out var g) && g.ValueKind == JsonValueKind.Number)
            {
                playSeen = Math.Max(playSeen, g.GetInt64());
            }
            else if (command is "stop" or "channel_test" or "abx_start")
            {
                TakePlayer(args.RootElement);
            }
        }
    }

    /// <summary>A stop, the channel check or a blind test numbered by the app: starts numbered up to it don't begin any more.</summary>
    private void TakePlayer(JsonElement args)
    {
        if (args.TryGetProperty("generation", out var g) && g.ValueKind == JsonValueKind.Number)
        {
            playBarrier = Math.Max(playBarrier, g.GetInt64());
        }
    }

    private NowPlaying Play(JsonElement args)
    {
        string path = args.GetProperty("path").GetString() ?? "";
        // A numbered start overtaken (the stand-in opens a file at once: by one done before it
        // that was asked for after it, or by a stop, a check or a test): it doesn't begin.
        if (args.TryGetProperty("generation", out var gen) && gen.ValueKind == JsonValueKind.Number)
        {
            long g = gen.GetInt64();
            playSeen = Math.Max(playSeen, g);
            if (g < playSeen || g <= playBarrier)
            {
                throw CoreException.FromJson("""{"code":"playSuperseded"}"""u8);
            }
        }
        device = args.GetProperty("deviceUid").GetString() ?? Q7;
        if (DeviceList.All(d => d.Uid != device))
        {
            throw CoreException.FromJson("""{"code":"openFailed","device":"?","detail":"no such output"}"""u8);
        }
        // (As in the core, what played has ended by the time the output refuses.)
        if (WontOpen.Contains(device))
        {
            active = false;
            nowRev++;
            throw CoreException.FromJson("""{"code":"deviceBusy"}"""u8);
        }
        exclusive = args.GetProperty("exclusive").GetBoolean();
        int at = queue.IndexOf(path);
        if (args.TryGetProperty("index", out var i) && i.ValueKind == JsonValueKind.Number)
        {
            at = i.GetInt32();
        }
        if (at < 0 || at >= queue.Count || queue[at] != path)
        {
            queue = [path];
            at = 0;
        }
        index = at;
        test = null;
        Crossfading = false;
        Truncating = false;
        active = true;
        finished = false;
        outputError = null;
        Plays++;
        paused = args.TryGetProperty("paused", out var p) && p.GetBoolean();
        position = args.TryGetProperty("startAt", out var s) && s.ValueKind == JsonValueKind.Number ? s.GetDouble() : 0;
        nowRev++;
        return NowOf(Current);
    }

    private List<ExpandedFile> Expand(JsonElement paths)
    {
        var files = new List<ExpandedFile>();
        foreach (string path in paths.EnumerateArray().Select(p => p.GetString() ?? ""))
        {
            if (Expansions.TryGetValue(path, out var expanded))
            {
                files.AddRange(expanded);
            }
            else if (Format.IsAudioPath(path))
            {
                files.Add(new ExpandedFile { Path = path });
            }
        }
        return files;
    }

    private DspResult SetDsp(JsonElement args)
    {
        string uid = args.GetProperty("deviceUid").GetString() ?? "";
        var settings = args.Deserialize(Json.DspSettings) ?? DspSettings.Defaults;
        // An impulse response is read (a made-up one: stereo, 48 kHz, half a second); a file
        // that isn't there is the core's refusal.
        IrInfo? ir = null;
        if (settings.Convolution is { } file)
        {
            if (!File.Exists(file))
            {
                throw FakeEq.Error("irUnreadable", "the file isn't there");
            }
            ir = new IrInfo { Name = System.IO.Path.GetFileName(file), Channels = 2, Rate = 48000, Seconds = 0.5 };
        }
        dsp[uid] = settings;
        // What plays there continues with the new chain: its new signal path, as the core answers.
        return uid == device && active ? new DspResult { Signal = SignalOf(Current), Convolution = ir } : new DspResult { Convolution = ir };
    }

    /// <summary>
    /// The outputs in Bit-perfect mode, all of them, as the core takes them: what plays restarts
    /// in place (its new signal path answered) if its output came in or left, unless
    /// <c>restart</c> is false.
    /// </summary>
    private byte[] SetBitPerfect(JsonElement args)
    {
        var next = args.GetProperty("keys").EnumerateArray().Select(k => k.GetString() ?? "").ToHashSet(StringComparer.Ordinal);
        bool restart = !args.TryGetProperty("restart", out var r) || r.ValueKind != JsonValueKind.False;
        string key = DeviceList.First(d => d.Uid == device).Key;
        bool moved = bitPerfect.Contains(key) != next.Contains(key);
        bitPerfect = next;
        if (!moved || !restart || !active || test is not null)
        {
            return Null;
        }
        nowRev++;
        return JsonSerializer.SerializeToUtf8Bytes(SignalOf(Current), Json.Signal);
    }

    /// <summary>The outputs in Bit-perfect mode as last sent (by settings key).</summary>
    public IReadOnlyCollection<string> BitPerfectOutputs
    {
        get
        {
            lock (gate)
            {
                return [.. bitPerfect];
            }
        }
    }

    /// <summary>
    /// <c>store_reads</c>, as the core's readers take a store: the EQ's file an object (its presets
    /// a list, each with an id and a name), the playlists a list of them, each with an id, a name,
    /// when made and changed, and its entries. Any other name: true.
    /// </summary>
    private static bool StoreReads(string name, string text)
    {
        JsonNode? node;
        try
        {
            node = JsonNode.Parse(text);
        }
        catch (JsonException)
        {
            return name is not ("eq.json" or "playlists.json");
        }
        static bool Has(JsonNode? o, string key, JsonValueKind kind) => o is JsonObject obj && obj[key] is { } v && v.GetValueKind() == kind;
        return name switch
        {
            "eq.json" => node is JsonObject eq && (eq["presets"] is null || eq["presets"] is JsonArray presets
                && presets.All(p => Has(p, "id", JsonValueKind.String) && Has(p, "name", JsonValueKind.String) && (p!["bands"] is null || p["bands"] is JsonArray))),
            "playlists.json" => node is JsonArray lists && lists.All(p => Has(p, "id", JsonValueKind.String) && Has(p, "name", JsonValueKind.String)
                && Has(p, "created", JsonValueKind.Number) && Has(p, "updated", JsonValueKind.Number) && Has(p, "entries", JsonValueKind.Array)),
            _ => true,
        };
    }

    private byte[] MarkFavorite(JsonElement args)
    {
        string path = args.GetProperty("path").GetString() ?? "";
        var mark = (marks.GetValueOrDefault(path) ?? new Mark()) with
        {
            Fav = args.GetProperty("on").GetBoolean(),
            At = args.GetProperty("on").GetBoolean() ? DateTimeOffset.UtcNow.ToUnixTimeSeconds() : 0,
        };
        if (mark.Fav || mark.Rating != 0)
        {
            marks[path] = mark;
        }
        else
        {
            marks.Remove(path);
        }
        marksRev++;
        return JsonSerializer.SerializeToUtf8Bytes(marksRev, Json.Int64);
    }

    private byte[] MarkRating(JsonElement args)
    {
        string path = args.GetProperty("path").GetString() ?? "";
        int rating = Math.Clamp(args.GetProperty("rating").GetInt32(), 0, 5);
        var mark = (marks.GetValueOrDefault(path) ?? new Mark()) with { Rating = rating };
        if (mark.Fav || mark.Rating != 0)
        {
            marks[path] = mark;
        }
        else
        {
            marks.Remove(path);
        }
        marksRev++;
        return JsonSerializer.SerializeToUtf8Bytes(marksRev, Json.Int64);
    }

    private byte[] MarkAlbum(JsonElement args)
    {
        string id = args.GetProperty("id").GetString() ?? "";
        if (args.GetProperty("on").GetBoolean())
        {
            albumMarks[id] = new AlbumMark { At = DateTimeOffset.UtcNow.ToUnixTimeSeconds() };
        }
        else
        {
            albumMarks.Remove(id);
        }
        marksRev++;
        return JsonSerializer.SerializeToUtf8Bytes(marksRev, Json.Int64);
    }

    /// <summary>The dynamics measured, as the core answers: nothing new when asked with the library's revision.</summary>
    private DynamicsUpdate Dynamics(JsonElement args)
    {
        MakeMore();
        long rev = Library.Revision * 1000 + measuredRev;
        bool same = args.TryGetProperty("rev", out var asked) && asked.ValueKind == JsonValueKind.Number && asked.GetInt64() == rev;
        if (same)
        {
            return new DynamicsUpdate { Rev = rev };
        }
        var tracksMeasured = new Dictionary<string, Dynamics>(Library.TrackDynamics);
        foreach (var (path, d) in measured)
        {
            tracksMeasured.TryAdd(path, d);
        }
        var albums = new Dictionary<string, Dynamics>(Library.AlbumDynamics);
        foreach (var album in Library.Albums.Where(a => !albums.ContainsKey(a.Id)))
        {
            var all = album.Tracks.Select(i => tracksMeasured.GetValueOrDefault(Library.Tracks[i].Path)).ToList();
            if (all.Count > 0 && all.All(d => d?.Dr is not null))
            {
                albums[album.Id] = new Dynamics { Dr = Math.Round(all.Average(d => d!.Dr!.Value)), Lra = all.Max(d => d!.Lra) + 1.5 };
            }
        }
        return new DynamicsUpdate { Rev = rev, Tracks = tracksMeasured, Albums = albums };
    }

    /// <summary>
    /// The loudest peak per channel since the last call, as a string quartet swells and settles:
    /// a slow phrase, a quicker bowing, and a little of each bar's own, the right a touch apart
    /// from the left. Silence when nothing plays.
    /// </summary>
    private List<double> Meter()
    {
        if (!Running)
        {
            return [];
        }
        double t = position;
        double phrase = 7 * Math.Sin(2 * Math.PI * t / 11);
        double bowing = 3 * Math.Sin(2 * Math.PI * t / 1.7);
        double Channel(double offset) =>
            Math.Min(-0.8, -15 + phrase + bowing * Math.Cos(offset) + offset + (jitter.NextDouble() - 0.5) * 4);
        return [Channel(0), Channel(1.3)];
    }

    private static string? CoverUrl(string file) => File.Exists(file) ? new Uri(file).AbsoluteUri : null;

    private sealed record Track(string Path, string Title, double Duration, int Rate, int Bits);
}
