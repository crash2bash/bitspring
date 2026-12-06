using System.ComponentModel;
using System.Text;
using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

/// <summary>Lyrics.svelte's timing: which line is sung at a position, and where the position is between two polls.</summary>
public static class LyricsTiming
{
    /// <summary>A line shows this much before its time: the eye gets there as the voice does.</summary>
    public const double Lead = 0.15;

    /// <summary>Between two polls the position runs on from the last one, never more than this: a stall must not run the words ahead.</summary>
    public const double MaxRunOn = 0.6;

    /// <summary>After the listener scrolls, the view leaves them be for this long.</summary>
    public static readonly TimeSpan HandsOff = TimeSpan.FromSeconds(4);

    /// <summary>Where the sung line rests: this far down the view (a third, where the eye rests).</summary>
    public const double Rest = 0.36;

    /// <summary>The lines to show: a long intro gets the break marker too, so the first words aren't lit before they're sung.</summary>
    public static IReadOnlyList<LyricsLine> Rows(Lyrics l) =>
        l.Synced && (l.Lines.FirstOrDefault()?.Time ?? 0) > 4 ? [new LyricsLine { Time = 0, Text = "" }, .. l.Lines] : l.Lines;

    /// <summary>The line sung at <paramref name="pos"/> (seconds): the last whose time has come, <see cref="Lead"/> early; −1 before the first.</summary>
    public static int LineAt(IReadOnlyList<LyricsLine> rows, double pos)
    {
        int i = -1;
        for (int k = 0; k < rows.Count; k++)
        {
            if (rows[k].Time is not double time || time > pos + Lead)
            {
                break;
            }
            i = k;
        }
        return i;
    }

    /// <summary>The position now: the last report's, run on by the time since it came while the music runs (never more than <see cref="MaxRunOn"/>).</summary>
    public static double Position(double reported, double since, bool running) =>
        running ? reported + Math.Min(Math.Max(since, 0), MaxRunOn) : reported;

    /// <summary>Whether a line reads right to left: by its first letter that has a direction (the web UI's <c>dir="auto"</c>).</summary>
    public static bool IsRightToLeft(string text)
    {
        foreach (var rune in text.EnumerateRunes())
        {
            int v = rune.Value;
            if (v is (>= 0x0590 and <= 0x08FF) or (>= 0xFB1D and <= 0xFDFF) or (>= 0xFE70 and <= 0xFEFF) or (>= 0x10800 and <= 0x10FFF) or (>= 0x1E800 and <= 0x1EFFF))
            {
                return true;
            }
            if (Rune.IsLetter(rune))
            {
                return false;
            }
        }
        return false;
    }

    /// <summary>Where they came from, in words (<c>lyrics.from*</c>).</summary>
    public static string SourceKey(string source) => source switch
    {
        "online" => "lyrics.fromLrclib",
        "sidecar" => "lyrics.fromLrc",
        _ => "lyrics.fromFile",
    };
}

/// <summary>A line of the lyrics as shown: its words, its time, whether it was sung, is sung now.</summary>
public sealed partial class LyricLineItem(LyricsLine line, int index) : ObservableObject
{
    public LyricsLine Line { get; } = line;

    public int Index { get; } = index;

    public string Text => Line.Text;

    public double? Time => Line.Time;

    /// <summary>An instrumental break (no words).</summary>
    public bool IsBreak => Line.Text.Length == 0;

    public bool IsRightToLeft { get; } = LyricsTiming.IsRightToLeft(line.Text);

    [ObservableProperty]
    public partial bool IsPast { get; internal set; }

    [ObservableProperty]
    public partial bool IsCurrent { get; internal set; }
}

/// <summary>Where the lookup of the track's lyrics is.</summary>
public enum LyricsPhase
{
    Loading,
    Done,
    /// <summary>LRCLIB couldn't be reached (only an online lookup fails: the file's own never does).</summary>
    Failed,
}

/// <summary>
/// The lyrics on the Now Playing screen (Lyrics.svelte, +page.svelte's lyrics key; the Apple
/// app's LyricsStore): shown in place of the cover while the lyrics key is on, looked up for the
/// track on show, the line sung following the music. Those found this run (by path and whether
/// LRCLIB may be asked) show at once on coming back; a failed lookup is not kept.
/// </summary>
/// <remarks>
/// LRCLIB is asked only when the settings' "Find lyrics online" is on: that switch is the one
/// "Search online" turns on, as the web UI's does. Nothing is looked up while the lyrics are off.
/// </remarks>
public sealed partial class LyricsStore : ObservableObject
{
    private readonly PlayerApi api;
    private readonly PlayerStore player;
    private readonly SettingsStore settingsStore;
    private readonly UiSettings settings;
    private readonly Dictionary<string, Lyrics?> found = [];
    private string? asked;
    private int lookups;
    private IReadOnlyList<LyricsLine> lines = [];

    public LyricsStore(PlayerApi api, PlayerStore player, SettingsStore settingsStore, UiSettings settings)
    {
        this.api = api;
        this.player = player;
        this.settingsStore = settingsStore;
        this.settings = settings;
        On = settings.Bool("lyrics", false);
        player.PropertyChanged += OnPlayerChanged;
        settingsStore.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(SettingsStore.LyricsOnline))
            {
                Look();
            }
        };
        Follow();
    }

    /// <summary>The listener's lyrics key (kept under <c>lyrics</c>).</summary>
    [ObservableProperty]
    public partial bool On { get; private set; }

    /// <summary>The lyrics show: the key is on, a track is on show and the channel check isn't playing.</summary>
    [ObservableProperty]
    public partial bool Showing { get; private set; }

    /// <summary>The key can be pressed: a track is on show, not the channel check.</summary>
    [ObservableProperty]
    public partial bool CanShow { get; private set; }

    [ObservableProperty]
    public partial LyricsPhase Phase { get; private set; }

    [ObservableProperty]
    public partial Lyrics? Lyrics { get; private set; }

    [ObservableProperty]
    public partial IReadOnlyList<LyricLineItem> Rows { get; private set; } = [];

    /// <summary>The line sung now; −1 before the first (or untimed lyrics).</summary>
    [ObservableProperty]
    public partial int Active { get; private set; } = -1;

    /// <summary>"From the .lrc file", "From LRCLIB, not timed to the music".</summary>
    [ObservableProperty]
    public partial string SourceText { get; private set; } = "";

    /// <summary>None found, and LRCLIB may not be asked: the screen offers "Search online".</summary>
    [ObservableProperty]
    public partial bool OffersOnline { get; private set; }

    /// <summary>The lyrics are timed to the music: lines can be played from.</summary>
    public bool Synced => Lyrics?.Synced == true;

    /// <summary>What the screen says with no lyrics: "No lyrics for this track" and its help.</summary>
    public string NoneHelp => player.Strings.T(settingsStore.LyricsOnline ? "lyrics.noneOnline" : "lyrics.noneHelp");

    /// <summary>The lyrics key (L): on or off.</summary>
    public void Toggle() => SetOn(!On);

    public void SetOn(bool on)
    {
        if (on == On)
        {
            return;
        }
        On = on;
        settings.Put("lyrics", on);
        Follow();
    }

    /// <summary>"Search online": the settings' switch goes on (LRCLIB may be asked from now on), and the track is looked up.</summary>
    public void SearchOnline() => settingsStore.SetLyricsOnline(true);

    /// <summary>"Try again" after LRCLIB couldn't be reached.</summary>
    public void Retry()
    {
        asked = null;
        Look();
    }

    /// <summary>Plays from line <paramref name="row"/> (timed lyrics only).</summary>
    public Task SeekToAsync(LyricLineItem row) => row.Time is double time && Synced ? player.SeekAsync(time) : Task.CompletedTask;

    private void OnPlayerChanged(object? sender, PropertyChangedEventArgs e)
    {
        switch (e.PropertyName)
        {
            case nameof(PlayerStore.Shown) or nameof(PlayerStore.Testing):
                Follow();
                break;
            case nameof(PlayerStore.Strings):
                Words();
                OnPropertyChanged(nameof(NoneHelp));
                break;
        }
    }

    private void Follow()
    {
        CanShow = player.Shown is not null && !player.Testing;
        Showing = On && CanShow;
        Look();
    }

    /// <summary>The track on show looked up, while the lyrics show (once per track and switch: a fresh report of the same track doesn't start over).</summary>
    private void Look()
    {
        OnPropertyChanged(nameof(NoneHelp));
        if (!Showing || player.Shown is not { } now)
        {
            return;
        }
        bool online = settingsStore.LyricsOnline;
        string key = $"{now.Path}\n{online}";
        if (key == asked)
        {
            return;
        }
        asked = key;
        if (found.TryGetValue(key, out var known))
        {
            Show(LyricsPhase.Done, known);
            return;
        }
        Show(LyricsPhase.Loading, null);
        _ = LookAsync(now, online, key, ++lookups);
    }

    private async Task LookAsync(NowPlaying now, bool online, string key, int mine)
    {
        Lyrics? lyrics;
        try
        {
            lyrics = await api.LyricsAsync(now.Path, now.Title, now.Artist, now.Album, now.Duration > 0 ? now.Duration : null, online).ConfigureAwait(false);
        }
        catch (Exception)
        {
            await player.Ui.Resume();
            if (mine == lookups)
            {
                Show(LyricsPhase.Failed, null);
                // (Asked again on "Try again", or when the track or the switch changes.)
                asked = null;
            }
            return;
        }
        await player.Ui.Resume();
        found[key] = lyrics is { Lines.Count: > 0 } ? lyrics : null;
        if (mine == lookups)
        {
            Show(LyricsPhase.Done, found[key]);
        }
    }

    private void Show(LyricsPhase phase, Lyrics? lyrics)
    {
        Phase = phase;
        Lyrics = lyrics;
        lines = lyrics is null ? [] : LyricsTiming.Rows(lyrics);
        Rows = [.. lines.Select((l, i) => new LyricLineItem(l, i))];
        Active = -1;
        OnPropertyChanged(nameof(Synced));
        Words();
    }

    private void Words()
    {
        var s = player.Strings;
        SourceText = Lyrics is { } l ? s.List(s.T(LyricsTiming.SourceKey(l.Source)), l.Synced ? null : s.T("lyrics.untimed")) : "";
        OffersOnline = Phase == LyricsPhase.Done && Lyrics is null && !settingsStore.LyricsOnline;
    }

    /// <summary>
    /// The line sung at the position now (the screen asks every frame): the last report's run on
    /// by at most <see cref="LyricsTiming.MaxRunOn"/>. Answers whether it changed.
    /// </summary>
    public bool Tick()
    {
        if (Lyrics is not { Synced: true })
        {
            return false;
        }
        var status = player.Status;
        bool running = status.Active && !status.Paused && !status.Buffering;
        double pos = LyricsTiming.Position(status.Position, player.SinceStatus.TotalSeconds, running);
        return SetActive(LyricsTiming.LineAt(lines, pos));
    }

    /// <summary>The line sung is <paramref name="i"/>: the rows before it are past.</summary>
    public bool SetActive(int i)
    {
        if (i == Active)
        {
            return false;
        }
        // (The rows first: whoever hears of Active paints them as they now are.)
        foreach (var row in Rows)
        {
            row.IsPast = row.Index < i;
            row.IsCurrent = row.Index == i;
        }
        Active = i;
        return true;
    }
}
