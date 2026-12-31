using System.Collections.ObjectModel;
using System.Diagnostics;
using System.Text.Json;
using BitSpring.Core;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;

namespace BitSpring.Model;

/// <summary>
/// An error the player shows (in the signal card, where the web UI shows <c>error</c>): which
/// message (<see cref="Key"/>, an <c>err.*</c> key), the track it is about and the core's reason
/// (none for a message that needs none, <c>err.noAudio</c>). Worded by
/// <see cref="Words.ErrorLine"/>, in whatever language is on then.
/// </summary>
public sealed record UiError(string Key, string? Name, EngineError? Cause);

/// <summary>
/// The player's brain, as the web UI's page has it (apps/desktop/src/routes/+page.svelte) and the
/// Apple app's PlayerStore: the queue and the playing entry, shuffle and repeat, the outputs, the
/// status polled from the core and the track it plays, and what the Now Playing screen and the
/// title bar show of them, ready to bind. The queue is the UI's: it hands the core the paths
/// (<c>set_queue</c>) and plays one by index (<c>play_file</c>); the core goes on to the next by
/// itself and the player catches up (<c>nowRev</c>, <c>queueIndex</c>). Given a
/// <see cref="ResumeStore"/>, it keeps where listening is as it goes, and at the next start shows
/// the queue again waiting there, paused, with nothing opened until Play (the Android app's
/// resume: Resume.cs).
/// </summary>
/// <remarks>
/// Used on the UI thread, and every change it makes happens there (the dispatcher it is given
/// brings each answer back), so its state changes in one order, as on the web UI's one thread.
/// The commands wait off it, on the backend's threads. Built only on <see cref="PlayerApi"/>, so
/// it runs the same on <see cref="RustBackend"/> and on <see cref="FakeBackend"/>. It lives as
/// long as the app: the system's media keys and the phone remote reach it with no screen up.
/// </remarks>
public sealed partial class PlayerStore : ObservableObject
{
    /// <summary>How often the status is asked for while music plays (the position, the lamp).</summary>
    public static readonly TimeSpan PollPlaying = TimeSpan.FromMilliseconds(250);

    /// <summary>How often at rest.</summary>
    public static readonly TimeSpan PollIdle = TimeSpan.FromSeconds(2);

    /// <summary>How often the place is kept while music plays (the app can be ended without a word).</summary>
    public static readonly TimeSpan KeepEvery = TimeSpan.FromSeconds(10);

    private readonly PlayerApi api;
    private readonly UiSettings settings;
    private readonly IUiDispatcher ui;
    private readonly ResumeStore? resume;
    private readonly bool ready;

    private QueueState q = QueueState.Empty;
    /// <summary>Bumped on every change of the queue: what the place was last kept for.</summary>
    private int queueVersion;
    /// <summary>What to call queue entries whose file names don't say it, and their lengths, by path.</summary>
    private readonly Dictionary<string, SavedLabel> labels = [];
    private readonly Dictionary<string, double> durations = [];

    /// <summary>The queue's entry waits to resume here, nothing loaded in the core (see <see cref="Waiting"/>); null: not waiting.</summary>
    private Waiting? waiting;
    /// <summary>The queue played to its end (finished, or its output let go after that): a later start begins it again.</summary>
    private bool ended;
    /// <summary>The start's look at the place kept is over: from now on the place is kept as it changes.</summary>
    private bool keeping;
    private KeepKey? kept;
    private CancellationTokenSource? keepTimer;
    /// <summary>When <see cref="Status"/> was read (a <see cref="Stopwatch"/> timestamp): the position runs on from there while playing.</summary>
    private long statusAt = Stopwatch.GetTimestamp();
    /// <summary>The core's nowRev shown; when it moves, the queue went on by itself.</summary>
    private long knownRev;
    /// <summary>Status reads asked for so far, and the one <see cref="Status"/> came from: a read asked before the channel check began says nothing of it.</summary>
    private int statusAsks, statusFrom;
    /// <summary>The status read asked for last before the channel check began.</summary>
    private int testFrom;
    /// <summary>Bumped when <c>set_dsp</c> answers a new signal path: a <c>now_playing</c> asked before it is older.</summary>
    private int signalSeq;
    /// <summary>What plays is to be read again at the next poll, whatever the core's nowRev says.</summary>
    private bool nowStale;

    /// <summary>Each output's processing, by settings key (<c>dspByDevice</c>). An output without an entry has the defaults.</summary>
    private readonly Dictionary<string, DspEntry> dspByDevice;
    /// <summary>The processing last picked for an output, by settings key, until the core has answered that pick (its number: <see cref="dspAsks"/>).</summary>
    private readonly Dictionary<string, (int Seq, DspSettings Settings)> dspWanted = [];
    private int dspAsks;
    /// <summary>Per output (settings key), the last pick sent or waiting: the next for that output goes to the core once it is answered.</summary>
    private readonly Dictionary<string, Task> dspTurns = [];
    /// <summary>The settings keys of the outputs DoP is switched on for: DSD goes to them as DoP, not PCM.</summary>
    private List<string> dopDevices;
    private string lastOutput;
    private string lastSelected;
    /// <summary>Bumped on every switch of output: only the latest one goes on to restart the track.</summary>
    private int switches;
    /// <summary>
    /// Bumped by every start of a track or of the channel check, and by what takes the player
    /// from them (the queue cleared, a blind test): each is sent to the core with its number,
    /// and an older start neither begins there nor has its answer shown here.
    /// </summary>
    private int playSeq;

    /// <summary>What still plays was taken out of the queue while the next start is on its way: should that fail, it stops.</summary>
    private bool stopIfNotStarted;
    /// <summary>The queue entry the latest start is starting, wherever it is moved meanwhile (−1: none on its way): the channel check overtaking it plays it afterwards.</summary>
    private int starting = -1;

    /// <summary>The core's error for a numbered start overtaken while its file opened (it didn't begin).</summary>
    private const string Superseded = "playSuperseded";

    private bool visible;
    private bool polling;
    private bool pollAgain;
    private CancellationTokenSource? pollTimer;
    private IDisposable? events;

    // One at a time and the latest only: the queue (and the play modes) as they stand when the
    // call goes out.
    private bool queueDirty;
    private bool queueMirroring;
    private bool modesDirty;
    private bool modesMirroring;

    private string? lyricsFor;
    private int lyricsAsked;

    /// <summary>
    /// The player over <paramref name="api"/>, with the UI's <paramref name="settings"/> (shuffle,
    /// repeat, the output and its processing stay as they were left, from launch to launch), in
    /// the language of <paramref name="strings"/>, its changes made on <paramref name="ui"/>;
    /// where listening is kept in <paramref name="resume"/> (none: not kept, the stand-in's
    /// design work). Nothing is asked of the core until <see cref="LoadAsync"/>.
    /// </summary>
    public PlayerStore(PlayerApi api, UiSettings settings, Strings strings, IUiDispatcher ui, ResumeStore? resume = null)
    {
        this.api = api;
        this.settings = settings;
        this.ui = ui;
        this.resume = resume;
        Marks = new MarksStore(api, ui);
        Marks.Changed += Refresh;
        Status = new Status();
        Queue = [];
        Index = -1;
        Devices = [];
        Shuffle = settings.Bool("shuffle", false);
        Repeat = settings.String("repeat", "off") switch
        {
            "all" => RepeatMode.All,
            "one" => RepeatMode.One,
            _ => RepeatMode.Off,
        };
        Selected = settings.String("device", "");
        Exclusive = settings.Bool("exclusive", true);
        LoadBitPerfect();
        dopDevices = [.. settings.StringList("dopDevices")];
        dspByDevice = settings.Decoded("dspByDevice", ModelJson.Default.DictionaryStringDspEntry) ?? [];
        Fades = settings.Bool("fades", false);
        Crossfade = settings.Double("crossfade", 0);
        lastOutput = $"{Selected}|{Exclusive}";
        lastSelected = Selected;
        lastDopDevice = Selected;
        launchDevice = Selected;
        eqHintDismissed = [.. settings.StringList("eqHintDismissed")];
        PlayedFrom = PlayedFrom.Decode(settings.String("playedFrom", ""));
        FolderPlayOn = settings.Bool("folderPlayOn", true);
        PlayOnPlug = settings.Bool("playOnPlug", false);
        playOnTail = settings.String("folderPlayOnTail", "") is { Length: > 0 } tail ? tail : null;
        Strings = strings;
        ready = true;
        Refresh();
    }

    // MARK: What the core says

    /// <summary>The language the store words things in; set it to switch language.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(EqHintLine))]
    public partial Strings Strings { get; set; }

    /// <summary>The player's state as last polled.</summary>
    [ObservableProperty]
    public partial Status Status { get; private set; }

    /// <summary>The track the core has loaded (playing, paused, or finished and kept), or null.</summary>
    [ObservableProperty]
    public partial NowPlaying? Now { get; private set; }

    /// <summary>The player's own error (a track that didn't start, the outputs that couldn't be listed), shown in the signal card.</summary>
    [ObservableProperty]
    public partial UiError? Error { get; private set; }

    /// <summary>A track is being started (the play key waits).</summary>
    [ObservableProperty]
    public partial bool Loading { get; private set; }

    /// <summary>The queue's paths, in the order they play.</summary>
    [ObservableProperty]
    public partial IReadOnlyList<string> Queue { get; private set; }

    /// <summary>The entry playing (or loaded); −1: none.</summary>
    [ObservableProperty]
    public partial int Index { get; private set; }

    [ObservableProperty]
    public partial bool Shuffle { get; private set; }

    [ObservableProperty]
    public partial RepeatMode Repeat { get; private set; }

    /// <summary>The outputs, as last listed.</summary>
    [ObservableProperty]
    public partial IReadOnlyList<Device> Devices { get; private set; }

    /// <summary>The output picked (its uid), as saved under <c>device</c>.</summary>
    [ObservableProperty]
    public partial string Selected { get; private set; }

    /// <summary>WASAPI exclusive mode: the DAC's rate follows each track, other apps are kept out.</summary>
    [ObservableProperty]
    public partial bool Exclusive { get; private set; }

    /// <summary>The EQ state (which preset plays where), once read.</summary>
    [ObservableProperty]
    public partial EqState? EqState { get; private set; }

    /// <summary>
    /// Where in the library the queue was started (null: elsewhere: a file opened, the phone
    /// remote, streaming), kept from launch to launch under <c>playedFrom</c> as Android and the
    /// Apple app keep it: where a click on the playing track's cover leads (<see cref="CoverPlace.Of"/>).
    /// </summary>
    [ObservableProperty]
    public partial PlayedFrom? PlayedFrom { get; private set; }

    partial void OnPlayedFromChanged(PlayedFrom? value)
    {
        if (ready)
        {
            settings.Put("playedFrom", value?.Encoded ?? "");
        }
    }

    /// <summary>The playing track has lyrics of its own (an .lrc file beside it, or its tags).</summary>
    [ObservableProperty]
    public partial bool HasLyrics { get; private set; }

    // MARK: What the screens show, worked out from the above

    /// <summary>
    /// The track on show: what the core has loaded (<see cref="Now"/>), else the queue's entry
    /// waiting to resume, as the queue knows it (its name, the album and cover kept with it, no
    /// signal: the readout goes by <see cref="Now"/> and sees nothing playing). Null: nothing.
    /// </summary>
    [ObservableProperty]
    public partial NowPlaying? Shown { get; private set; }

    // (What the screens bind to about the track on show, as plain values: a compiled binding never
    // passes a value gone back to null on to its function, so none is bound through one.)

    /// <summary>A track is on show (<see cref="Shown"/> isn't null).</summary>
    [ObservableProperty]
    public partial bool HasShown { get; private set; }

    /// <summary>The track on show's path; "" with nothing.</summary>
    [ObservableProperty]
    public partial string ShownPath { get; private set; } = "";

    /// <summary>The track on show's title; "" with nothing (the bar at the foot).</summary>
    [ObservableProperty]
    public partial string ShownTitle { get; private set; } = "";

    [ObservableProperty]
    public partial bool HasArtist { get; private set; }

    [ObservableProperty]
    public partial bool HasAlbumLine { get; private set; }

    /// <summary>With nothing on show, what the web UI says under the title: how to start, and the promise; "" otherwise.</summary>
    [ObservableProperty]
    public partial string IdleHint { get; private set; } = "";

    /// <summary>The cover's name for a screen reader: "Cover of Strings in Winter"; "" with nothing.</summary>
    [ObservableProperty]
    public partial string CoverLabel { get; private set; } = "";

    /// <summary>Previous can be pressed: a track on show, no blind test running.</summary>
    [ObservableProperty]
    public partial bool CanPrevNow { get; private set; }

    /// <summary>The position can be moved: a track on show with a length, no blind test running.</summary>
    [ObservableProperty]
    public partial bool CanSeek { get; private set; }

    /// <summary>Play can be pressed: not loading, and a track on show or a queue.</summary>
    [ObservableProperty]
    public partial bool CanPlayNow { get; private set; }

    /// <summary>The output picked is a network player (UPnP, Chromecast).</summary>
    [ObservableProperty]
    public partial bool IsNetworkOutput { get; private set; }

    [ObservableProperty]
    public partial bool HasOutputRate { get; private set; }

    /// <summary>Bit-perfect, processed, or nothing playing: the colour of the play key, the current row, the output's dot.</summary>
    [ObservableProperty]
    public partial SignalState SignalState { get; private set; }

    /// <summary>Music plays now (loaded and not paused): the play key shows pause, the meters move.</summary>
    [ObservableProperty]
    public partial bool Playing { get; private set; }

    [ObservableProperty]
    public partial bool CanNext { get; private set; }

    /// <summary>The playing track can carry the heart (a file, not a streaming track).</summary>
    [ObservableProperty]
    public partial bool CanMark { get; private set; }

    [ObservableProperty]
    public partial bool IsFavorite { get; private set; }

    /// <summary>"I. Allegro"; "Nothing playing" with nothing loaded.</summary>
    [ObservableProperty]
    public partial string Title { get; private set; } = "";

    [ObservableProperty]
    public partial string? Artist { get; private set; }

    /// <summary>"Strings in Winter, 2021"</summary>
    [ObservableProperty]
    public partial string? AlbumLine { get; private set; }

    /// <summary>The playing track's artwork, as the core hands it over (a <c>data:</c> or <c>file:</c> URL); null: none, or nothing loaded.</summary>
    [ObservableProperty]
    public partial string? Cover { get; private set; }

    /// <summary>The position as last polled (seconds); <see cref="PositionNow"/> runs on between polls.</summary>
    [ObservableProperty]
    public partial double Position { get; private set; }

    /// <summary>The track's length: the core's while it plays, else the track's own.</summary>
    [ObservableProperty]
    public partial double Duration { get; private set; }

    /// <summary>"1:17"; "–:––" with nothing loaded.</summary>
    [ObservableProperty]
    public partial string PositionText { get; private set; } = "";

    /// <summary>"4:11"; "–:––" with nothing loaded.</summary>
    [ObservableProperty]
    public partial string DurationText { get; private set; } = "";

    /// <summary>The signal card in words.</summary>
    [ObservableProperty]
    public partial Readout Readout { get; private set; } = null!;

    /// <summary>The output played on, else the one picked, else the system's default.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(DeviceUid))]
    public partial Device? Device { get; private set; }

    /// <summary>The uid of <see cref="Device"/>; "" with none (for the bindings).</summary>
    public string DeviceUid => Device?.Uid ?? "";

    /// <summary>The name of the output: the one playing, else the one picked.</summary>
    [ObservableProperty]
    public partial string DeviceName { get; private set; } = "";

    /// <summary>The picked output's processing.</summary>
    [ObservableProperty]
    public partial DspSettings Dsp { get; private set; } = DspSettings.Defaults;

    /// <summary>The EQ preset that plays on the picked output; null: EQ off there.</summary>
    [ObservableProperty]
    public partial string? EqName { get; private set; }

    /// <summary>The title bar's Enhancers key: "off", "upsampling", "upsampling, equalizer".</summary>
    [ObservableProperty]
    public partial string EnhancersSummary { get; private set; } = "";

    /// <summary>The title bar's output key: the output's name ("FiiO Q7"), or "Choose an output".</summary>
    [ObservableProperty]
    public partial string OutputName { get; private set; } = "";

    /// <summary>The rate beside it: what the output runs at for the loaded track, else its own rate ("192 kHz").</summary>
    [ObservableProperty]
    public partial string? OutputRate { get; private set; }

    /// <summary>
    /// The colour of the output key's dot: the signal's while something plays; with nothing
    /// playing, bit-perfect where the output can play bit-perfect, processed where it can't.
    /// Never <see cref="SignalState.None"/>.
    /// </summary>
    [ObservableProperty]
    public partial SignalState OutputDot { get; private set; }

    /// <summary>The bar at the foot of the other sections: "Bit-perfect, 192 kHz" while music plays (the page's mini player); empty otherwise.</summary>
    [ObservableProperty]
    public partial string SignalTag { get; private set; } = "";

    /// <summary>The queue's heading: "4 tracks, 24 min" (the length once every track's is known); empty for an empty queue.</summary>
    [ObservableProperty]
    public partial string QueueSummary { get; private set; } = "";

    /// <summary>The queue's rows, for the list beside the signal card.</summary>
    public ObservableCollection<QueueRow> QueueRows { get; } = [];

    /// <summary>The listener's hearts.</summary>
    public MarksStore Marks { get; }

    /// <summary>The settings key of the output picked.</summary>
    public string SelectedKey => KeyOf(Selected);

    /// <summary>DoP is switched on for the picked output.</summary>
    public bool Dop => dopDevices.Contains(SelectedKey);

    /// <summary>The position now, between two polls: for a seek bar drawn every frame. Waiting to resume, the place.</summary>
    public double PositionNow()
    {
        if (waiting is { } w && !Testing)
        {
            return w.Position;
        }
        double p = Status.Position;
        if (Status.Active && !Status.Paused)
        {
            p += Stopwatch.GetElapsedTime(statusAt).TotalSeconds;
        }
        return Math.Clamp(p, 0, Math.Max(Status.Duration, 0));
    }

    /// <summary>What to call a queue entry: its title once seen (or its CUE sheet's), else its file's name without the track number.</summary>
    public string Label(string path) => labels.GetValueOrDefault(path)?.Title ?? Format.TrackName(path);

    /// <summary>The uid of a network player (UPnP or Chromecast), which may take a moment to be found.</summary>
    public static bool IsNetworkUid(string uid) =>
        uid.StartsWith("upnp:", StringComparison.Ordinal) || uid.StartsWith("cast:", StringComparison.Ordinal);

    // Any change of state: what is shown follows.
    partial void OnStringsChanged(Strings value) => Refresh();
    partial void OnStatusChanged(Status value)
    {
        FollowSleep();
        Refresh();
    }
    partial void OnNowChanged(NowPlaying? value) => Refresh();
    partial void OnErrorChanged(UiError? value) => Refresh();
    partial void OnQueueChanged(IReadOnlyList<string> value) => Refresh();
    partial void OnIndexChanged(int value) => Refresh();
    partial void OnRepeatChanged(RepeatMode value) => Refresh();
    partial void OnDevicesChanged(IReadOnlyList<Device> value) => Refresh();
    partial void OnSelectedChanged(string value) => Refresh();
    partial void OnEqStateChanged(EqState? value) => Refresh();
    partial void OnLoadingChanged(bool value)
    {
        CanPlayNow = !value && (Shown is not null || QueueRows.Count > 0);
        KeepIfChanged();
        WatchPlayOn();
    }
    partial void OnPlayingChanged(bool value) => KeepWhilePlaying(value);
    partial void OnTestingChanged(bool value) => Refresh();

    private void Refresh()
    {
        if (!ready)
        {
            return;
        }
        var s = Strings;
        var live = Status.HasLiveSignal ? Now : null;
        var shown = Now ?? WaitingTrack();
        Shown = shown;
        Device = Devices.FirstOrDefault(d => d.Uid == Selected) ?? Devices.FirstOrDefault(d => d.IsDefault) ?? Devices.FirstOrDefault();
        DeviceName = live?.DeviceName ?? Device?.Name ?? "";
        SignalState = Signals.StateOf(Now, Status);
        RefreshBitPerfect();
        Playing = Status.HasLiveSignal && !Status.Paused;
        CanNext = q.Index < q.Paths.Count - 1 || (Repeat == RepeatMode.All && q.Paths.Count > 0);
        // (The track waiting to resume can carry the heart too: marks go by the file.)
        CanMark = !InBlindTest && MarksStore.Markable(shown?.Path);
        IsFavorite = CanMark && Marks.IsFavorite(shown!.Path);
        Rating = CanMark ? Marks.RatingOf(shown!.Path) : 0;
        Title = shown?.Title ?? s.T("np.idle");
        Artist = shown?.Artist;
        AlbumLine = shown is null || s.List(shown.Album, shown.Year) is not { Length: > 0 } album ? null : album;
        Cover = shown?.Cover;
        Duration = Status.Active ? Status.Duration : shown?.Duration ?? 0;
        HasShown = shown is not null;
        ShownPath = shown?.Path ?? "";
        ShownTitle = shown?.Title ?? "";
        HasArtist = !string.IsNullOrEmpty(Artist);
        HasAlbumLine = !string.IsNullOrEmpty(AlbumLine);
        IdleHint = shown is null ? s.Sentences(s.T("np.hint"), s.T("np.promise")) : "";
        CoverLabel = shown is null ? "" : s.T("common.cover", ("album", shown.Album ?? shown.Title));
        CanPrevNow = shown is not null && !Testing;
        CanSeek = shown is not null && Duration > 0 && !Testing;
        Position = Math.Clamp((Testing ? null : waiting?.Position) ?? Status.Position, 0, Math.Max(Duration, 0));
        PositionText = shown is null ? "–:––" : Format.Clock(Position);
        DurationText = shown is null ? "–:––" : Format.Clock(Duration);
        Readout = Readout.Of(Now, Status, DeviceName, s, Error is { } e ? s.ErrorLine(e) : null, Testing, Now is null && !Testing ? shown?.Title : null);
        Dsp = DspOf(SelectedKey);
        EqName = EqState?.PresetName(SelectedKey);
        // (Bit-perfect mode passes the output's processing by, the lossy headroom too: nothing is
        // on, as it plays.)
        EnhancersSummary = BitPerfectModeOn ? Enhancers.Summary(s, DspSettings.Defaults with { Headroom = false }, null) : Enhancers.Summary(s, Dsp, EqName);
        OutputName = DeviceName.Length == 0 ? s.T("dev.choose") : s.DeviceLabel(DeviceName);
        string? nominal = Device is { NominalRate: > 0 } d ? $"{s.Khz(d.NominalRate)} {s.T("unit.khz")}" : null;
        OutputRate = Status.Finished ? null : s.LiveRate(live) ?? nominal;
        HasOutputRate = !string.IsNullOrEmpty(OutputRate);
        IsNetworkOutput = Device?.Network == true;
        SignalTag = SignalState == SignalState.None ? ""
            : s.List(s.T(SignalState == SignalState.BitPerfect ? "signal.bitPerfect" : "signal.processing"), s.LiveRate(live));
        OutputDot = SignalState != SignalState.None ? SignalState
            : Device?.BitPerfectCapable != false ? SignalState.BitPerfect : SignalState.Processed;
        CanSleepAfterTrack = shown is not null && !ended && !Testing;
        ShowSleep();
        RefreshQueueRows();
        FollowEqHint();
        KeepIfChanged();
        WatchPlayOn();
    }

    /// <summary>The stand-in for the entry waiting to resume (see <see cref="Shown"/>); null when nothing waits.</summary>
    private NowPlaying? WaitingTrack()
    {
        if (waiting is not { } w || q.Index < 0 || q.Index >= q.Paths.Count)
        {
            return null;
        }
        string path = q.Paths[q.Index];
        return new NowPlaying
        {
            Path = path,
            Title = Label(path),
            Artist = labels.GetValueOrDefault(path)?.Artist,
            Album = w.Album,
            Cover = w.Cover,
            Duration = w.Duration > 0 ? w.Duration : durations.GetValueOrDefault(path),
            Signal = new Signal(),
            Rev = -1,
        };
    }

    private void SetWaiting(Waiting? next)
    {
        if (next == waiting)
        {
            return;
        }
        string? before = WaitingTrack()?.Path;
        waiting = next;
        Refresh();
        // The track waiting to resume has its lyrics key as it would playing.
        if (Now is null && WaitingTrack() is { } track && track.Path != before)
        {
            _ = CheckLyricsAsync(track);
        }
    }

    private void RefreshQueueRows()
    {
        var s = Strings;
        double? Length(string path) =>
            durations.TryGetValue(path, out double d) && d > 0 ? d
            : Now is { } now && now.Path == path && now.Duration > 0 ? now.Duration
            : null;

        var lengths = q.Paths.Select(Length).ToList();
        QueueSummary = q.Paths.Count == 0 ? ""
            : s.List(s.Tn("lib.nTracks", q.Paths.Count), lengths.All(l => l is not null) ? s.LongDuration(lengths.Sum(l => l!.Value)) : null);

        for (int i = 0; i < q.Paths.Count; i++)
        {
            string path = q.Paths[i];
            var row = new QueueRow(i, s.Num(i + 1), path, Label(path), lengths[i] is double l ? Format.Clock(l) : null) { IsCurrent = i == q.Index, CanDown = i < q.Paths.Count - 1 };
            if (i == QueueRows.Count)
            {
                QueueRows.Add(row);
            }
            else if (!QueueRows[i].Says(row))
            {
                QueueRows[i] = row;
            }
            else
            {
                QueueRows[i].IsCurrent = row.IsCurrent;
                QueueRows[i].CanDown = row.CanDown;
            }
        }
        while (QueueRows.Count > q.Paths.Count)
        {
            QueueRows.RemoveAt(QueueRows.Count - 1);
        }
        CanPlayNow = !Loading && (Shown is not null || QueueRows.Count > 0);
    }

    // MARK: Start-up

    /// <summary>The queue to start with, from wherever the app got it (the stand-in's sample).</summary>
    public void AdoptQueue(IReadOnlyList<string> paths, int index)
    {
        MarkPlayOnTail(null);
        SetQueue(QueueState.Empty.Replacing(paths) with { Index = index });
    }

    /// <summary>The lengths of tracks the queue may hold (from the library, or the stand-in), for its rows and its total.</summary>
    public void RememberDurations(IEnumerable<KeyValuePair<string, double>> more)
    {
        foreach (var (path, seconds) in more)
        {
            durations[path] = seconds;
        }
        Refresh();
    }

    /// <summary>
    /// What the web page did once, at its start: the saved fades and crossfade, the queue and the
    /// play modes, the outputs and the picked one's processing, the marks and the EQ state, and
    /// from then on the core's events; and the place listening stopped at last time, waiting to
    /// resume (nothing plays: Play starts it). Completes when the first answers are in and the
    /// processing is sent: from then on a track can be played.
    /// </summary>
    public async Task LoadAsync()
    {
        // First, before anything can start a track: the outputs in Bit-perfect mode, whose
        // processing a track mustn't start with (a track and the check wait for it).
        SendBitPerfectAtStart();
        if (!Fades)
        {
            Quietly(api.SetFadesAsync(false));
        }
        if (Crossfade > 0)
        {
            Quietly(api.SetCrossfadeAsync(Crossfade));
        }
        MirrorQueue();
        MirrorModes();
        events ??= api.Subscribe(e => ui.Post(() => OnEvent(e)));
        var marks = Marks.LoadAsync();
        await ComeBackAsync();
        // The devices first, so the picked output and whose settings to send are known.
        await RefreshDevicesAsync();
        lastDop = Dop;
        _ = LoadEqAsync();
        // A step down the core took while no screen saw it is the output's setting now.
        try
        {
            var engine = await OnUi(api.StatusAsync());
            AdoptFilterStep(engine.FilterStep);
            AdoptDsdStep(engine.DsdStep);
        }
        catch (Exception)
        {
            // (Read again at the first poll.)
        }
        await ApplyDspAsync(DspOf(SelectedKey));
        loaded.TrySetResult();
        await marks;
        await CatchUpQuietlyAsync();
    }

    /// <summary>
    /// At the start: the place kept last time comes back as a queue waiting to resume, when the
    /// core has nothing loaded and nothing was queued meanwhile, without the entries whose files
    /// are gone. Nothing is opened: the track shows paused at its place until Play. From then on
    /// the place is kept as it changes.
    /// </summary>
    private async Task ComeBackAsync()
    {
        if (resume is null)
        {
            return;
        }
        var store = resume;
        var (saved, there) = await Task.Run(() =>
        {
            var place = store.Load();
            return (place, place?.Paths.Distinct().ToDictionary(p => p, store.StillThere));
        }).ConfigureAwait(false);
        Status? engine;
        try
        {
            engine = await api.StatusAsync().ConfigureAwait(false);
        }
        catch (Exception)
        {
            engine = null;
        }
        await ui.Resume();
        // An app that queued something meanwhile, or a core that plays already: theirs wins.
        bool untouched = q.Paths.Count == 0 && Now is null && !Loading;
        if (saved is not null && there is not null && untouched && engine?.Active != true
            && ResumeRules.DropGone(saved.Queue, new Waiting(saved.Position, saved.Duration, saved.Album, saved.Cover), p => there[p]) is { } back)
        {
            foreach (var (path, label) in saved.Labels)
            {
                labels[path] = label;
            }
            SetQueue(back.Queue);
            SetWaiting(back.Waiting);
        }
        keeping = true;
        KeepIfChanged();
    }

    private void OnEvent(CoreEvent e)
    {
        switch (e.Name)
        {
            // The player changed by itself (the next track, the end of the queue, a device
            // gone, a key in the system's media controls): its state now.
            case "player":
                PollNow();
                break;
            // A mark made without the screens (the phone remote, the API, a scan).
            case "marks":
                _ = Marks.LoadAsync();
                break;
            // The phone remote and the local API: carried out like the player's own keys.
            case "remote":
                if (ReadRemote(e.PayloadJson) is { } command)
                {
                    _ = OnRemoteAsync(command);
                }
                break;
            // A DAC or headphones plugged in or pulled out.
            case "outputs":
                if (ReadOutputs(e.PayloadJson) is { } change)
                {
                    _ = OutputsChangedAsync(change.Arrived);
                }
                break;
        }
    }

    private static RemoteCommand? ReadRemote(string json)
    {
        try
        {
            return JsonSerializer.Deserialize(json, ModelJson.Default.RemoteCommand);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    // MARK: Polling

    /// <summary>
    /// The app can be seen (<c>true</c>) or not: the status is polled while it can, often while
    /// music plays, every two seconds at rest, never while it is out of sight. What the player
    /// changes by itself comes in between at once, as a <c>player</c> event, seen or not.
    /// </summary>
    public void SetVisible(bool on)
    {
        if (on == visible)
        {
            return;
        }
        visible = on;
        CountSleep();
        if (on)
        {
            ShowSleep();
            PollNow();
        }
        else
        {
            pollTimer?.Cancel();
            pollTimer = null;
        }
    }

    private TimeSpan PollEvery =>
        Loading || Testing || (Status.HasLiveSignal && (!Status.Paused || Status.Buffering)) ? PollPlaying : PollIdle;

    /// <summary>The state now (one look at a time: asked for while one runs, another follows it at once).</summary>
    public void PollNow()
    {
        pollTimer?.Cancel();
        pollTimer = null;
        if (polling)
        {
            pollAgain = true;
            return;
        }
        polling = true;
        _ = PollOnceAsync();
    }

    private async Task PollOnceAsync()
    {
        // (A failure is asked again at the next turn.)
        await CatchUpQuietlyAsync();
        // The channel check is over: back to the queue's track, from its start (as the web page
        // does); a place waiting to resume waits on.
        if (Testing && Status.Finished)
        {
            Testing = false;
            await QuietlyAsync(api.StopAsync());
            ShowNow(null);
            if (q.Index >= 0 && waiting is null)
            {
                await PlayIndexNowAsync(q.Index);
            }
        }
        // It ended any other way (stopped, or its output failed): over too, but nothing plays on
        // after it; the output's error is said. (A read asked before the check began is no news.)
        else if (Testing && statusFrom > testFrom && (!Status.Active || Status.Error is not null))
        {
            var failed = Status.Error;
            Testing = false;
            if (Status.Active)
            {
                await QuietlyAsync(api.StopAsync());
            }
            ShowNow(null);
            if (failed is not null)
            {
                Error = new UiError("err.test", null, failed);
            }
        }
        polling = false;
        if (pollAgain)
        {
            pollAgain = false;
            PollNow();
        }
        else if (visible)
        {
            var timer = new CancellationTokenSource();
            pollTimer = timer;
            _ = PollLaterAsync(PollEvery, timer.Token);
        }
    }

    private async Task PollLaterAsync(TimeSpan after, CancellationToken token)
    {
        try
        {
            await Task.Delay(after, token).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            return;
        }
        await ui.Resume();
        if (!token.IsCancellationRequested)
        {
            PollNow();
        }
    }

    /// <summary>The state now, before acting on it (tests, the remote with no screen up).</summary>
    public Task RefreshAsync() => CatchUpQuietlyAsync();

    private async Task CatchUpQuietlyAsync()
    {
        try
        {
            await CatchUpAsync();
        }
        catch (Exception)
        {
            // Asked again at the next look.
        }
    }

    /// <summary>Fetches the status; when the core has moved on to another track by itself, shows it.</summary>
    private async Task CatchUpAsync()
    {
        int asked = ++statusAsks;
        var s = await OnUi(api.StatusAsync());
        statusFrom = Math.Max(statusFrom, asked);
        bool released = Status.Active && !s.Active && Now is not null && s.AdvanceError is null;
        statusAt = Stopwatch.GetTimestamp();
        // (Waiting to resume, what has finished in the core was a test. And a jump back from the
        // queue's end plays its last track again. While the core lets the output go its answer is
        // the one before, "buffering": nothing to go by.)
        if (!Testing && !InBlindTest && waiting is null)
        {
            if (s.Finished)
            {
                ended = true;
            }
            else if (s.Active && !s.Buffering)
            {
                ended = false;
            }
        }
        Status = s;
        // At the end of the queue the core lets the DAC go and its rate goes back to the
        // system's: the output key's rate follows.
        if (released)
        {
            _ = RefreshDevicesAsync();
        }
        AdoptFilterStep(s.FilterStep);
        AdoptDsdStep(s.DsdStep);
        if ((s.NowRev == knownRev && !nowStale) || Loading)
        {
            return;
        }
        bool started = s.NowRev != knownRev;
        knownRev = s.NowRev;
        nowStale = false;
        int seq = signalSeq;
        var n = await OnUi(api.NowPlayingAsync());
        // New processing answered while this was on its way: its signal is the newer one.
        if (seq != signalSeq && Now is { } current && n?.Path == current.Path)
        {
            n = n with { Signal = current.Signal };
        }
        // The queue stopped at a track it couldn't open: nothing is loaded (the core still names
        // the track before it), the player shows that track and why. (The channel check is no
        // track: it stays on show until it ends.)
        if (Testing)
        {
            return;
        }
        ShowNow(s.AdvanceError is not null && !s.Active ? null : n);
        if (n is not null)
        {
            // A track the core started by itself: what it plays wins over a place waited at.
            ended = s.Finished;
            SetWaiting(null);
        }
        // (Waiting to resume with nothing loaded, the entry waited at stays the queue's.)
        if (s.QueueIndex is int i && (n is not null || waiting is null))
        {
            SetIndex(i);
        }
        if (s.AdvanceError is { } advance)
        {
            Error = new UiError("err.play", advance.Name, advance.Error);
        }
        else if (started && s.Active && n is not null && Error?.Key == "err.play")
        {
            // (Refused before, after a long pause say: Play pressed again, and the core could
            // start it this time.)
            Error = null;
        }
    }

    private void ShowNow(NowPlaying? next)
    {
        bool had = Now is not null;
        Now = next;
        // The track's own title from its tags, for its queue row from now on. (A file without a
        // title in its tags is named after its file by the core: left to the queue's own way of
        // naming it.)
        if (next is not null && next.Title.Length > 0 && next.Title != Format.FileName(next.Path) && labels.GetValueOrDefault(next.Path)?.Title != next.Title)
        {
            labels[next.Path] = new SavedLabel { Title = next.Title, Artist = next.Artist };
            Refresh();
        }
        if (next?.Path != lyricsFor)
        {
            lyricsFor = next?.Path;
            _ = CheckLyricsAsync(next);
        }
        // Nothing loaded any more: the output key goes back to the list's rate, so read the
        // list again (the output stays at what the last track set).
        if (had && next is null)
        {
            _ = RefreshDevicesAsync();
        }
    }

    private async Task CheckLyricsAsync(NowPlaying? n)
    {
        int mine = ++lyricsAsked;
        bool has = false;
        if (n is not null)
        {
            try
            {
                var lyrics = await OnUi(api.LyricsAsync(n.Path, n.Title, n.Artist, n.Album, n.Duration, online: false));
                has = lyrics is { Lines.Count: > 0 };
            }
            catch (Exception)
            {
                // None found, as far as the key can tell.
            }
        }
        if (mine == lyricsAsked)
        {
            HasLyrics = has;
        }
    }

    // MARK: Playing

    private async Task PlayIndexNowAsync(int i, double startAt = 0, bool paused = false)
    {
        // (At the start: not before the core has the outputs in Bit-perfect mode, see LoadAsync.)
        await BitPerfectSentAsync();
        if (i < 0 || i >= q.Paths.Count || Selected.Length == 0)
        {
            return;
        }
        string path = q.Paths[i];
        // Numbered, and sent at once: the core begins only the latest start once its file is
        // open (one on a slow disk never begins over a later one, nor keeps it waiting), and
        // only the latest one's answer is shown here.
        int mine = ++playSeq;
        starting = i;
        Loading = true;
        Testing = false;
        NowPlaying n;
        string? asked = null;
        try
        {
            await OnUi(api.SetQueueAsync(q.Paths, i, knownRev));
            if (mine != playSeq)
            {
                return;
            }
            (string uid, bool alone) = (Selected, Exclusive);
            asked = uid;
            n = await OnUi(api.PlayFileAsync(path, uid, alone, startAt, Dop, i, paused, mine));
            (playedOn, playedAlone) = (uid, alone);
        }
        catch (Exception e)
        {
            // Overtaken (the core then says so, or what failed is no longer what the listener
            // asked for): the newer start, the cleared queue or the test has the player.
            if (mine != playSeq)
            {
                return;
            }
            (i, starting) = (starting, -1);
            if (stopIfNotStarted)
            {
                // (Numbered: a start asked for since begins all the same.)
                stopIfNotStarted = false;
                Quietly(api.StopAsync(mine));
                ShowNow(null);
            }
            if (e is CoreException { Code: Superseded })
            {
                Loading = false;
                PollNow();
                return;
            }
            if (asked is not null)
            {
                refusedOn = asked;
            }
            Error = new UiError("err.play", Label(path), PlayerApi.EngineErrorOf(e));
            // Waiting to resume, the place stays; another entry that didn't start waits in its
            // stead, from its start (as Play would try it next).
            if (waiting is not null && i != q.Index)
            {
                waiting = Waiting.Start;
            }
            SetIndex(i);
            // The output refused it in mid-track, and the core let the track go for the try: it
            // waits at its place, for Play or for its output to come back.
            if (waiting is null && startAt > 0 && !await ActiveAsync())
            {
                if (mine != playSeq)
                {
                    return;
                }
                double length = Now?.Path == path ? Now.Duration : 0;
                ShowNow(null);
                waiting = new Waiting(startAt, length);
            }
            Refresh();
            Loading = false;
            PollNow();
            return;
        }
        // Overtaken after the core began it: what overtook it (a newer start, a stop, the
        // check, a blind test, all numbered) replaces it in the core; nothing here is shown.
        if (mine != playSeq)
        {
            return;
        }
        int at = starting;
        starting = -1;
        stopIfNotStarted = false;
        ShowNow(n);
        knownRev = n.Rev;
        ended = false;
        waiting = null;
        // Where the new track starts, until the next poll says more: the position, the seek
        // bar and "previous" go by it in the meantime, not by the old track's (nor its signal's
        // verdict, nor a crossfade into it).
        statusAt = Stopwatch.GetTimestamp();
        Status = Status with
        {
            Active = true,
            Paused = paused,
            Finished = false,
            Position = startAt,
            Duration = n.Duration,
            NowRev = n.Rev,
            BitPerfect = null,
            SourceTruncated = null,
            Crossfading = false,
        };
        SetIndex(at);
        // (Entries taken out or moved while its file opened have shifted it: the core still has the
        // place it was asked at.)
        if (at != i)
        {
            MirrorQueue();
        }
        Error = null;
        Loading = false;
        // (The core's `player` event follows too; this shows the new state at once.)
        PollNow();
    }

    /// <summary>Whether the core has a track loaded (yes, too, when it can't say).</summary>
    private async Task<bool> ActiveAsync()
    {
        try
        {
            return (await OnUi(api.StatusAsync())).Active;
        }
        catch (Exception)
        {
            return true;
        }
    }

    /// <summary>Plays queue entry <paramref name="index"/> from its start.</summary>
    [RelayCommand(AllowConcurrentExecutions = true)]
    public Task PlayIndexAsync(int index) => PlayIndexNowAsync(index);

    /// <summary>
    /// Replaces the queue with <paramref name="paths"/> and plays from <paramref name="start"/>.
    /// With shuffle on, the rest follows in a random order. <paramref name="source"/>: where in
    /// the library it was started (null: elsewhere). <paramref name="playOn"/>: they are a folder's,
    /// in the order shown, and go on into the next folder; anything else stops at its end.
    /// </summary>
    public async Task PlayPathsAsync(IReadOnlyList<string> paths, int start, PlayedFrom? source = null, bool playOn = false)
    {
        replacing++;
        try
        {
            MarkPlayOnTail(playOn && paths.Count > 0 ? paths[^1] : null);
            PlayedFrom = source;
            int from = start;
            SetQueue(q.Replacing(paths));
            if (Shuffle)
            {
                var next = q with { Index = -1 };
                SetQueue(next.Reordered(PlayOrder.Shuffled(next.Paths.Count, from, Random.Shared)));
                from = 0;
            }
            await PlayIndexNowAsync(from);
        }
        finally
        {
            replacing--;
        }
        WatchPlayOn();
    }

    /// <summary>Appends to the queue; starts playing if nothing is (waiting to resume, a track is there, paused: what is added waits behind it).</summary>
    public async Task EnqueueAsync(IReadOnlyList<string> paths)
    {
        int first = q.Paths.Count;
        // A fresh queue (nothing left of the one before, or none since the start): started from
        // nowhere in the library. Added to a queue still there, where it was started stays.
        if (first == 0)
        {
            PlayedFrom = null;
        }
        // (Added to by hand, the queue ends where the listener had it end: no next folder after it.)
        if (paths.Count > 0)
        {
            MarkPlayOnTail(null);
        }
        SetQueue(q.Appending(paths));
        if (waiting is null && (!Status.Active || Status.Finished))
        {
            await PlayIndexNowAsync(first);
        }
    }

    /// <summary>
    /// Plays <paramref name="paths"/> in a random order (the library's Shuffle): shuffle goes on
    /// and stays on, the queue becomes them, shuffled whole, and the first plays. The core hears
    /// of shuffle first: volume levelling treats a shuffled queue track by track.
    /// <paramref name="source"/>: where in the library it was started (null: elsewhere).
    /// </summary>
    public async Task PlayShuffledAsync(IReadOnlyList<string> paths, PlayedFrom? source = null)
    {
        if (paths.Count == 0)
        {
            return;
        }
        PlayedFrom = source;
        MarkPlayOnTail(null);
        if (!Shuffle)
        {
            Shuffle = true;
            settings.Put("shuffle", true);
        }
        var next = q.Replacing(paths) with { Index = -1 };
        SetQueue(next.Reordered(PlayOrder.Shuffled(next.Paths.Count, -1, Random.Shared)));
        await QuietlyAsync(api.SetPlayModesAsync(Shuffle, Repeat));
        await PlayIndexNowAsync(0);
    }

    /// <summary>
    /// What the queue calls tracks it is about to hold (the library's tags: a file's name says
    /// "2-03 Dawn"), and how long they are, for its rows and its total.
    /// </summary>
    public void RememberTracks(IEnumerable<(string Path, string Title, string? Artist, double Duration)> tracks)
    {
        foreach (var (path, title, artist, duration) in tracks)
        {
            labels[path] = new SavedLabel { Title = title, Artist = artist };
            if (duration > 0)
            {
                durations[path] = duration;
            }
        }
        Refresh();
    }

    /// <summary>
    /// Dropped or opened files and folders (or paths the app was started with) into the queue,
    /// as the web page's <c>addPaths</c>: the core turns them into audio files (folders walked in
    /// order, CUE sheets as their tracks, named as the sheet names them), which go to the end of
    /// the queue; with nothing playing the first of them starts. <paramref name="play"/> false
    /// (the command line at launch: the app never starts playing by itself): nothing starts, and
    /// with nothing on show the first of them waits to be played, from its start.
    /// </summary>
    public async Task AddPathsAsync(IReadOnlyList<string> paths, bool play = true)
    {
        List<ExpandedFile> files;
        try
        {
            files = await OnUi(api.ExpandPathsAsync(paths));
        }
        catch (Exception e)
        {
            Error = new UiError("err.addFiles", null, PlayerApi.EngineErrorOf(e));
            return;
        }
        if (files.Count == 0)
        {
            Error = new UiError("err.noAudio", null, null);
            return;
        }
        // (What was wrong with the last files added is past.)
        if (Error?.Key is "err.noAudio" or "err.addFiles")
        {
            Error = null;
        }
        foreach (var f in files)
        {
            if (f.Title is { } title)
            {
                labels[f.Path] = new SavedLabel { Title = title, Artist = f.Artist };
            }
        }
        List<string> added = [.. files.Select(f => f.Path)];
        if (play)
        {
            await EnqueueAsync(added);
            return;
        }
        int first = q.Paths.Count;
        if (first == 0)
        {
            PlayedFrom = null;
        }
        MarkPlayOnTail(null);
        SetQueue(q.Appending(added));
        if (waiting is null && Now is null)
        {
            SetQueue(q with { Index = first });
            SetWaiting(Waiting.Start);
        }
    }

    /// <summary>Takes entry <paramref name="index"/> out of the queue; the one playing (or being started) stops.</summary>
    public void Remove(int index)
    {
        if (index < 0 || index >= q.Paths.Count)
        {
            return;
        }
        var (rest, current) = q.Removing(index);
        bool opening = index == starting;
        // (A queue just replaced still has the old one's index: what plays is then none of its.)
        bool plays = rest.Index >= 0 && rest.Index < rest.Paths.Count && rest.Paths[rest.Index] == Now?.Path;
        if (opening && !current && waiting is null && Status.HasLiveSignal && plays)
        {
            // Another track plays on until this one is open. It starts again where it is: newer,
            // that keeps the one taken out from beginning, and what plays is the queue's either way.
            var (at, paused) = (PositionNow(), Status.Paused);
            SetQueue(rest);
            _ = PlayIndexNowAsync(rest.Index, at, paused);
            return;
        }
        if (opening)
        {
            // No longer wanted: numbered, the stop keeps it from beginning in the core once its
            // file is open (as in ClearQueue).
            int mine = ++playSeq;
            Quietly(api.StopAsync(mine));
            starting = -1;
            stopIfNotStarted = false;
            Loading = false;
        }
        else if (index < starting)
        {
            starting--;
        }
        if (current && waiting is not null)
        {
            // The track waited at taken out: the next one waits in its place, from its start (the
            // one before when it was the last; nothing is loaded to stop).
            bool any = rest.Paths.Count > 0;
            SetQueue(any ? rest with { Index = Math.Min(index, rest.Paths.Count - 1) } : rest);
            SetWaiting(any ? Waiting.Start : null);
            return;
        }
        if (opening && waiting is null)
        {
            // (What played till then has stopped with it.)
            SetQueue(rest with { Index = -1 });
            ShowNow(null);
            return;
        }
        SetQueue(rest);
        // (Another entry on its way takes its place in the core: a stop could come in after it. If
        // that one doesn't start, it is stopped then.)
        if (current && !Testing)
        {
            if (starting >= 0)
            {
                stopIfNotStarted = true;
                return;
            }
            Quietly(api.StopAsync());
            ShowNow(null);
        }
    }

    /// <summary>The entries at <paramref name="from"/> moved to before <paramref name="to"/>; what plays goes on playing.</summary>
    public void Move(IReadOnlyCollection<int> from, int to)
    {
        if (starting >= 0)
        {
            starting = (q with { Index = starting }).Moving(from, to).Index;
        }
        SetQueue(q.Moving(from, to));
    }

    /// <summary>Stops, and empties the queue (the place kept goes with it: that is what the listener means).</summary>
    [RelayCommand]
    public void ClearQueue()
    {
        // A track still being started is no longer wanted: numbered, the stop keeps it from
        // beginning in the core (whichever of their calls comes in first), and its answer isn't
        // shown here.
        int mine = ++playSeq;
        Quietly(api.StopAsync(mine));
        starting = -1;
        stopIfNotStarted = false;
        Loading = false;
        Testing = false;
        waiting = null;
        MarkPlayOnTail(null);
        SetQueue(QueueState.Empty.Replacing([]) with { Index = -1, NextPlace = 0 });
        ShowNow(null);
    }

    /// <summary>
    /// Pause or play on; with nothing loaded, plays the queue's entry (or its first). Waiting to
    /// resume, the track starts at the place, through the usual start.
    /// </summary>
    [RelayCommand(AllowConcurrentExecutions = true)]
    public async Task TogglePauseAsync()
    {
        if (waiting is { } w)
        {
            await PlayIndexNowAsync(q.Index, w.Position);
            return;
        }
        if (!Status.HasLiveSignal)
        {
            if (q.Paths.Count > 0)
            {
                await PlayIndexNowAsync(Math.Max(q.Index, 0));
            }
            return;
        }
        await QuietlyAsync(api.SetPausedAsync(!Status.Paused));
        await CatchUpQuietlyAsync();
        PollNow();
    }

    /// <summary>The next entry. With the queue on repeat its ends meet: next from the last track is the first.</summary>
    [RelayCommand(AllowConcurrentExecutions = true)]
    public async Task NextAsync()
    {
        if (q.Index < q.Paths.Count - 1)
        {
            await PlayIndexNowAsync(q.Index + 1);
        }
        else if (Repeat == RepeatMode.All && q.Paths.Count > 0)
        {
            await PlayIndexNowAsync(0);
        }
    }

    /// <summary>
    /// Back to the start of the track past its first 3 seconds, else the track before. Waiting to
    /// resume, the track before from its start (at the queue's first, the place goes back to its
    /// start, still without a sound).
    /// </summary>
    [RelayCommand(AllowConcurrentExecutions = true)]
    public async Task PreviousAsync()
    {
        bool rewind = waiting is null && PositionNow() > 3;
        if (rewind || (q.Index <= 0 && Repeat != RepeatMode.All))
        {
            await SeekAsync(0);
        }
        else
        {
            await PlayIndexNowAsync(q.Index > 0 ? q.Index - 1 : q.Paths.Count - 1);
        }
    }

    /// <summary>
    /// To <paramref name="seconds"/> into the track: shown at once, so the thumb doesn't jump back
    /// while the core catches up. Waiting to resume, the place moves, and no more: no sound.
    /// </summary>
    [RelayCommand(AllowConcurrentExecutions = true)]
    public async Task SeekAsync(double seconds)
    {
        if (waiting is { } w)
        {
            SetWaiting(w.Seek(seconds, Duration));
            Keep();
            return;
        }
        statusAt = Stopwatch.GetTimestamp();
        Status = Status with { Position = seconds };
        await QuietlyAsync(api.SeekAsync(seconds));
        Keep();
    }

    // MARK: Shuffle and repeat

    /// <summary>Shuffles the queue around the playing track, or puts it back in the order it was added in. Playback goes on.</summary>
    [RelayCommand(AllowConcurrentExecutions = true)]
    public Task ToggleShuffleAsync() => SetShuffleAsync(!Shuffle);

    private async Task SetShuffleAsync(bool on)
    {
        if (on == Shuffle)
        {
            return;
        }
        // The core may have moved on to the next track a moment ago: go by what plays now.
        await CatchUpQuietlyAsync();
        Shuffle = on;
        settings.Put("shuffle", on);
        MirrorModes();
        var order = on ? PlayOrder.Shuffled(q.Paths.Count, q.Index, Random.Shared) : PlayOrder.Straight(q.Straight);
        if (starting >= 0)
        {
            // (The entry still opening moves with the others: see Move.)
            starting = (q with { Index = starting }).Reordered(order).Index;
        }
        SetQueue(q.Reordered(order));
        // (The queue may stand as it did, when its order was the straight one already.)
        WatchPlayOn();
    }

    /// <summary>off → all → one → off, as the desktop's repeat key.</summary>
    [RelayCommand]
    public void CycleRepeat() => PickRepeat(PlayOrder.NextRepeat(Repeat));

    private void PickRepeat(RepeatMode mode)
    {
        if (mode == Repeat)
        {
            return;
        }
        Repeat = mode;
        settings.Put("repeat", mode.Name());
        MirrorModes();
    }

    // MARK: The heart

    [RelayCommand(AllowConcurrentExecutions = true)]
    public Task ToggleFavoriteAsync() =>
        Shown is { } shown && CanMark ? Marks.SetFavoriteAsync(shown.Path, !IsFavorite) : Task.CompletedTask;

    // MARK: Outputs

    /// <summary>
    /// Reads the outputs again; the picked one gone, what plays there pauses and the system's
    /// default takes its place, until the one gone is back (<see cref="leftBehind"/>).
    /// <paramref name="search"/>: also look for network players (the output picker's open). False
    /// when they couldn't be read.
    /// </summary>
    public async Task<bool> RefreshDevicesAsync(bool? search = null)
    {
        try
        {
            int mine = ++deviceAsks;
            var list = await OnUi(api.ListDevicesAsync(search ?? IsNetworkUid(Selected)));
            // (A list asked for before the one we have: an output plugged in since would seem gone.)
            if (mine < devicesFrom)
            {
                return true;
            }
            devicesFrom = mine;
            // The open output panel asks every few seconds: its lists are made again only when
            // the outputs did change (a list made again loses the pointer's hover).
            bool gone = OutputPlug.Gone(Devices, list, Selected);
            if (!list.SequenceEqual(Devices))
            {
                Devices = list;
            }
            if (gone)
            {
                // (A stand-in gone in turn leaves the first one awaited, not itself.)
                if (leftBehind is null || Selected != standIn)
                {
                    leftBehind = Selected;
                }
                pausing = PauseForGoneOutputAsync();
            }
        }
        catch (Exception e)
        {
            Error = new UiError("err.devices", null, PlayerApi.EngineErrorOf(e));
            return false;
        }
        // (Another look at the outputs, meanwhile, waits for the pause too: the default must not
        // take over what still plays.)
        if (pausing is { IsCompleted: false } pause)
        {
            await OnUi(pause);
        }
        // A network player answers a few seconds after start-up: don't give up on it.
        if (!Devices.Any(d => d.Uid == Selected) && !IsNetworkUid(Selected))
        {
            string fallback = (Devices.FirstOrDefault(d => d.IsDefault) ?? Devices.FirstOrDefault())?.Uid ?? "";
            if (Selected.Length == 0)
            {
                // Nothing picked yet (a first start): the default is taken as it is. What the
                // core already plays goes on where it is, unrestarted.
                Selected = fallback;
                lastSelected = fallback;
                lastOutput = $"{fallback}|{Exclusive}";
                settings.Put("device", fallback, byUser: false);
            }
            else if ((Devices.FirstOrDefault(d => d.IsDefault) ?? Devices.FirstOrDefault(d => !d.Network))?.Uid is { } local)
            {
                // (No output of this computer's left: the one that went stays picked until there
                // is one. Never a network player, which may be in another room.)
                // (The listener's pick is gone, not changed by them: a settings import still owed
                // may set the output.)
                SelectOutput(local, byUser: false);
                if (leftBehind is not null)
                {
                    standIn = local;
                }
            }
        }
        else
        {
            await PickAgainOnceBackAsync();
        }
        // Settings kept for an output take its name as the list has it now (they may have been
        // stored while it was away, or it was renamed).
        bool renamed = false;
        foreach (var d in Devices)
        {
            if (dspByDevice.TryGetValue(d.SettingsKey, out var entry) && entry.Name != d.Name)
            {
                dspByDevice[d.SettingsKey] = entry with { Name = d.Name };
                renamed = true;
            }
        }
        if (renamed)
        {
            settings.Put("dspByDevice", dspByDevice, ModelJson.Default.DictionaryStringDspEntry, byUser: false);
        }
        return true;
    }

    /// <summary>Plays on output <paramref name="uid"/> from now on (a track playing goes on there).</summary>
    [RelayCommand]
    public void PickDevice(string uid)
    {
        plugs++;
        leftBehind = null;
        testOutput = uid;
        SelectOutput(uid);
    }

    /// <summary>WASAPI exclusive mode on or off (a track playing goes on in the new mode).</summary>
    public void PickExclusive(bool on)
    {
        if (on == Exclusive)
        {
            return;
        }
        Exclusive = on;
        // Bit-perfect mode on this computer's outputs is exclusive access: without it, the mode
        // is off there too. The switch (and its one restart of what plays) waits for the core to
        // have the mode off; the setting is kept at once.
        if (!on && LeaveBitPerfectWithoutExclusive(() => OutputChanged()))
        {
            settings.Put("exclusive", Exclusive);
            return;
        }
        OutputChanged();
    }

    private void SelectOutput(string uid, bool byUser = true)
    {
        if (uid == Selected)
        {
            return;
        }
        Selected = uid;
        OutputChanged(byUser);
        DopChanged();
    }

    /// <summary>Switching output or mode mid-track: the same track goes on on the new output.</summary>
    private void OutputChanged(bool byUser = true)
    {
        settings.Put("device", Selected, byUser);
        settings.Put("exclusive", Exclusive);
        string key = $"{Selected}|{Exclusive}";
        if (key == lastOutput)
        {
            return;
        }
        lastOutput = key;
        bool moved = Selected != lastSelected;
        lastSelected = Selected;
        switching = SwitchOutputAsync(Selected, moved);
    }

    /// <summary>
    /// Another output (<paramref name="moved"/>) or mode: on another output, its own processing
    /// goes in first (the old output plays on meanwhile, untouched); then the track continues
    /// there, at the same position, paused if it was.
    /// </summary>
    private async Task SwitchOutputAsync(string uid, bool moved)
    {
        int mine = ++switches;
        if (moved)
        {
            FilterStepped = null;
            DsdStepped = null;
            await ApplyDspAsync(DspOf(KeyOf(uid)), uid);
        }
        // (A track being opened goes first: opened for the output or the mode before, it moves too.)
        if (mine == switches && Loading)
        {
            await TrackOpenedAsync();
            if (playedOn == uid && playedAlone == Exclusive)
            {
                return;
            }
        }
        // (A blind test begun meanwhile has the player.)
        if (mine != switches || Testing || InBlindTest || Loading || !Status.HasLiveSignal || q.Index < 0)
        {
            return;
        }
        var now = (Index: q.Index, At: PositionNow(), Status.Paused);
        tried = now;
        await PlayIndexNowAsync(now.Index, now.At, now.Paused);
    }

    // MARK: Processing

    /// <summary>The settings key of output <paramref name="uid"/>: the list's, else the uid itself.</summary>
    private string KeyOf(string uid) => Devices.FirstOrDefault(d => d.Uid == uid)?.SettingsKey ?? uid;

    /// <summary>An output's processing: as last picked, while the core hasn't answered that pick yet; else as kept.</summary>
    private DspSettings DspOf(string key) => dspWanted.TryGetValue(key, out var wanted) ? wanted.Settings : StoredDspOf(key);

    /// <summary>An output's processing as kept (what the core last took for it).</summary>
    private DspSettings StoredDspOf(string key) => dspByDevice.GetValueOrDefault(key)?.Settings ?? DspSettings.Defaults;

    /// <summary>
    /// Sends the processing settings of output <paramref name="uid"/> (the picked one unless
    /// said) to the core and keeps them as its own; a track playing there continues in place with
    /// the new chain. Completes when the core has answered. The settings are the output's at
    /// once (<see cref="Dsp"/>), so a second pick made before the core answers the first starts
    /// from it; the picks go to the core one at a time, and of picks waiting their turn only the
    /// latest is sent (each sends the whole set). What is kept is what the core took.
    /// </summary>
    public async Task ApplyDspAsync(DspSettings next, string? uid = null)
    {
        uid ??= Selected;
        // No output at all: nothing to apply them to.
        if (uid.Length == 0)
        {
            return;
        }
        string key = KeyOf(uid);
        var before = DspOf(key);
        // (What the core took last: an impulse response only picked, not answered yet, is no
        // reason to retry without it.)
        var kept = StoredDspOf(key);
        // A step down is said only while its filter (or DSD rate) is the one chosen.
        if (key == SelectedKey)
        {
            if (next.UpsampleFilter != before.UpsampleFilter || next.UpsampleTaps != before.UpsampleTaps)
            {
                FilterStepped = null;
            }
            if (next.DsdOut != before.DsdOut || next.DsdOrder != before.DsdOrder)
            {
                DsdStepped = null;
            }
        }
        int mine = ++dspAsks;
        dspWanted[key] = (mine, next);
        Refresh();
        // (One output's picks wait for each other only: another output's go at once.)
        var turn = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var waitFor = dspTurns.GetValueOrDefault(key) ?? Task.CompletedTask;
        dspTurns[key] = turn.Task;
        bool retry = false;
        try
        {
            await waitFor.ConfigureAwait(false);
            await ui.Resume();
            // A later pick for this output is waiting: it sends the whole set, this one nothing.
            if (Latest(key, mine))
            {
                retry = await SendDspAsync(key, mine, uid, next, kept);
            }
        }
        finally
        {
            turn.SetResult();
            if (dspTurns.GetValueOrDefault(key) == turn.Task)
            {
                dspTurns.Remove(key);
            }
        }
        // (Out of the turn: the retry takes one of its own.)
        if (retry)
        {
            await ApplyDspAsync(next with { Convolution = null }, uid);
        }
    }

    /// <summary>One pick to the core, in its turn, and kept once taken (before the next pick's turn: what the core took last is what stays kept). True: to send again without the impulse response, which failed.</summary>
    private async Task<bool> SendDspAsync(string key, int mine, string uid, DspSettings next, DspSettings kept)
    {
        DspResult result;
        try
        {
            result = await OnUi(api.SetDspAsync(uid, next, dopDevices.Contains(key)));
        }
        catch (Exception e)
        {
            // (Picked over meanwhile: the later pick's answer says how it went.)
            if (!Latest(key, mine))
            {
                return false;
            }
            dspWanted.Remove(key);
            Error = new UiError("err.dsp", null, PlayerApi.EngineErrorOf(e));
            Refresh();
            // An unreadable impulse response shouldn't take the rest of the settings down with
            // it (one just picked is the panel's to say).
            return next.Convolution is not null && next.Convolution == kept.Convolution;
        }
        Took(key, mine, next, result);
        return false;
    }

    /// <summary>The pick <paramref name="mine"/> is the latest made for output <paramref name="key"/> and not answered yet.</summary>
    private bool Latest(string key, int mine) => dspWanted.TryGetValue(key, out var wanted) && wanted.Seq == mine;

    /// <summary>The core took processing <paramref name="next"/> for output <paramref name="key"/> (pick <paramref name="mine"/>): kept, and its signal shown.</summary>
    private void Took(string key, int mine, DspSettings next, DspResult result)
    {
        if (Latest(key, mine))
        {
            dspWanted.Remove(key);
        }
        // An output that has only ever had the defaults gets no entry: nothing to copy from it.
        if (dspByDevice.ContainsKey(key) || next != DspSettings.Defaults)
        {
            StoreDsp(key, next);
        }
        // The impulse response shown is the picked output's (it may have changed meanwhile).
        if (key == SelectedKey)
        {
            Ir = result.Convolution;
        }
        if (result.Signal is { } signal && !Testing)
        {
            signalSeq++;
            if (Now is { } now)
            {
                Now = now with { Signal = signal };
            }
            else
            {
                // The track isn't on show yet (the first poll is on its way): read it again.
                nowStale = true;
            }
        }
        if (Error?.Key == "err.dsp")
        {
            Error = null;
        }
        Refresh();
        // The track restarted with the new chain: its level and load at once, not at the next
        // turn of the poll.
        if (result.Signal is not null)
        {
            PollNow();
        }
    }

    /// <summary>Keeps <paramref name="next"/> as the output <paramref name="key"/>'s own, under the name the list has for it.</summary>
    private void StoreDsp(string key, DspSettings next, bool byUser = true)
    {
        string name = Devices.FirstOrDefault(d => d.SettingsKey == key)?.Name ?? dspByDevice.GetValueOrDefault(key)?.Name ?? key;
        dspByDevice[key] = new DspEntry { Name = name, Settings = next };
        settings.Put("dspByDevice", dspByDevice, ModelJson.Default.DictionaryStringDspEntry, byUser);
    }

    // MARK: The phone remote and the local API

    private async Task OnRemoteAsync(RemoteCommand c)
    {
        // Out of sight the status is as old as the last look at it: look now.
        if (!visible)
        {
            await CatchUpQuietlyAsync();
        }
        // The blind test's sound only pauses, resumes and seeks: a track started from outside
        // would take the player from it.
        if (InBlindTest)
        {
            await BlindTestRemoteAsync(c);
            return;
        }
        switch (c.Kind)
        {
            case "toggle":
                await TogglePauseAsync();
                break;
            // (The API's own: play and pause that say which, and stop.)
            case "resume":
                if (waiting is not null || !Status.Active)
                {
                    await TogglePauseAsync();
                }
                else if (Status.Paused)
                {
                    await QuietlyAsync(api.SetPausedAsync(false));
                }
                break;
            case "pause":
                if (Status.Active && !Status.Paused)
                {
                    await QuietlyAsync(api.SetPausedAsync(true));
                }
                break;
            case "stop":
                await QuietlyAsync(api.StopAsync());
                Testing = false;
                ShowNow(null);
                break;
            case "next":
                await NextAsync();
                break;
            case "prev":
                await PreviousAsync();
                break;
            case "shuffle":
                await SetShuffleAsync(c.On ?? !Shuffle);
                break;
            case "repeat":
                PickRepeat(c.Mode ?? PlayOrder.NextRepeat(Repeat));
                break;
            case "seek" when c.Secs is double secs:
                await SeekAsync(secs);
                break;
            case "jump" when c.Index is int i:
                await PlayIndexNowAsync(i);
                break;
            case "play" when c.Paths is { } paths:
                await PlayPathsAsync(paths, c.Index ?? 0);
                break;
            case "enqueue" when c.Paths is { } paths:
                await EnqueueAsync(paths);
                break;
        }
        PollNow();
    }

    // MARK: The place listening is at, kept

    /// <summary>What the place is kept again for when it changes: the queue or its entry, the track, playing / paused / finished, the place waited at, a track being started. Not the position, which moves at every poll.</summary>
    private readonly record struct KeepKey(int Queue, Waiting? Waiting, long? Rev, bool Active, bool Paused, bool Finished, bool Loading);

    private void KeepIfChanged()
    {
        if (!keeping)
        {
            return;
        }
        var key = new KeepKey(queueVersion, waiting, Now?.Rev, Status.Active, Status.Paused, Status.Finished, Loading);
        if (key == kept)
        {
            return;
        }
        kept = key;
        Keep();
    }

    /// <summary>
    /// Keeps the place as it stands. Not while a track starts, nor while the channel check or a
    /// blind test has the player: the status is then not the queue's track's (the place was kept
    /// as the test took over, and stays so).
    /// </summary>
    private void Keep()
    {
        if (!keeping || Loading || Testing || InBlindTest || resume is null)
        {
            return;
        }
        resume.Save(PlaceNow());
    }

    /// <summary>
    /// The app is closing: the place as it stands, on disk before the core lets go of the DAC.
    /// Completes when it is written. Closed during the channel check or a blind test, the place
    /// kept as it took over is the one written: the music it interrupted, not the test's sound.
    /// </summary>
    public Task KeepNowAsync()
    {
        if (!keeping || resume is null)
        {
            return Task.CompletedTask;
        }
        if (!Testing && !InBlindTest)
        {
            resume.Save(PlaceNow());
        }
        return resume.FlushAsync();
    }

    /// <summary>While music plays, the place is kept every ten seconds too (the position moves on without a change of state).</summary>
    private void KeepWhilePlaying(bool on)
    {
        keepTimer?.Cancel();
        keepTimer = null;
        if (on && resume is not null)
        {
            keepTimer = new CancellationTokenSource();
            _ = KeepEveryAsync(keepTimer.Token);
        }
    }

    private async Task KeepEveryAsync(CancellationToken token)
    {
        while (true)
        {
            try
            {
                await Task.Delay(KeepEvery, token).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                return;
            }
            await ui.Resume();
            if (token.IsCancellationRequested)
            {
                return;
            }
            // Out of sight nothing is polled: the status is as old as the last look.
            if (!visible)
            {
                await CatchUpQuietlyAsync();
            }
            Keep();
        }
    }

    /// <summary>The place as it stands now (<see cref="ResumeRules.SpotToKeep"/>), with what the queue calls its entries.</summary>
    private SavedPlace? PlaceNow()
    {
        var n = Now;
        bool loaded = n is not null && Status.Active && !Status.Finished && !Loading;
        double length = Status.Duration > 0 ? Status.Duration : n?.Duration ?? 0;
        if (ResumeRules.SpotToKeep(q, waiting, loaded, ended, PositionNow(), length) is not { } spot)
        {
            return null;
        }
        string path = q.Paths[spot.Index];
        var w = spot.Index == q.Index ? waiting : null;
        var track = n is not null && n.Path == path && spot.Index == q.Index ? n : null;
        var words = new Dictionary<string, SavedLabel>();
        foreach (string p in q.Paths)
        {
            if (labels.TryGetValue(p, out var label))
            {
                words[p] = label;
            }
        }
        return new SavedPlace
        {
            Paths = q.Paths,
            Straight = q.Straight,
            NextPlace = q.NextPlace,
            Index = spot.Index,
            Position = spot.Position,
            Duration = spot.Duration,
            SavedAt = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(),
            Labels = words,
            Album = track?.Album ?? w?.Album,
            // (Embedded art is the file's own, read again from it; an address is kept.)
            Cover = (track?.Cover ?? w?.Cover) is { } cover && !cover.StartsWith("data:", StringComparison.Ordinal) ? cover : null,
        };
    }

    // MARK: The queue, mirrored to the core

    private void SetQueue(QueueState next)
    {
        if (next.Equals(q))
        {
            return;
        }
        q = next;
        queueVersion++;
        // (An empty queue was started nowhere: what is added next leads to its own album.)
        if (q.Paths.Count == 0)
        {
            PlayedFrom = null;
        }
        Queue = q.Paths;
        Index = q.Index;
        MirrorQueue();
        Refresh();
    }

    private void SetIndex(int i) => SetQueue(q with { Index = i });

    /// <summary>The queue to the core (<c>set_queue</c>) on every change of the queue or of the entry playing.</summary>
    private void MirrorQueue()
    {
        queueDirty = true;
        if (queueMirroring)
        {
            return;
        }
        queueMirroring = true;
        _ = MirrorQueueAsync();
    }

    private async Task MirrorQueueAsync()
    {
        while (queueDirty)
        {
            queueDirty = false;
            await QuietlyAsync(api.SetQueueAsync(q.Paths, q.Index >= 0 ? q.Index : null, knownRev));
        }
        queueMirroring = false;
    }

    /// <summary>The core decides what follows a track that ends, so it knows how the keys stand.</summary>
    private void MirrorModes()
    {
        modesDirty = true;
        if (modesMirroring)
        {
            return;
        }
        modesMirroring = true;
        _ = MirrorModesAsync();
    }

    private async Task MirrorModesAsync()
    {
        while (modesDirty)
        {
            modesDirty = false;
            await QuietlyAsync(api.SetPlayModesAsync(Shuffle, Repeat));
        }
        modesMirroring = false;
    }

    // MARK: Waiting on the core

    /// <summary>Awaits a call to the core, then goes on on the UI thread, whether it answered or failed.</summary>
    private async Task<T> OnUi<T>(Task<T> call)
    {
        try
        {
            return await call.ConfigureAwait(false);
        }
        finally
        {
            await ui.Resume();
        }
    }

    private async Task OnUi(Task call)
    {
        try
        {
            await call.ConfigureAwait(false);
        }
        finally
        {
            await ui.Resume();
        }
    }

    /// <summary>A command whose failure the web UI ignores too, awaited.</summary>
    private async Task QuietlyAsync(Task call)
    {
        try
        {
            await call.ConfigureAwait(false);
        }
        catch (Exception)
        {
            // As the web UI: nothing to show for it.
        }
        await ui.Resume();
    }

    /// <summary>The same, not awaited.</summary>
    private static void Quietly(Task call) =>
        call.ContinueWith(t => _ = t.Exception, CancellationToken.None, TaskContinuationOptions.OnlyOnFaulted, TaskScheduler.Default);
}
