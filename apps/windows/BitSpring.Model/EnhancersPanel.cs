using System.ComponentModel;
using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

/// <summary>One of a row of choices, or a radio button with its line of help.</summary>
public sealed record Choice(string Label, string? Help = null);

/// <summary>
/// The Enhancers panel (Enhancers.svelte, in the order of the Windows mock): the picked output's
/// processing as choices in words, the notices, the footer, and what a pick sends. Every pick
/// goes through <see cref="PlayerStore.ApplyDspAsync"/>, which keeps it as that output's own. The
/// panel's words follow the store's language; while the panel is open and levelling is on, how
/// much of the library is measured is asked again and again.
/// </summary>
public sealed partial class EnhancersPanel : ObservableObject
{
    private readonly PlayerStore player;
    private readonly IUiDispatcher ui;
    private IReadOnlyList<double?> upsampleValues = [];
    private CancellationTokenSource? polling;
    private bool open;

    public EnhancersPanel(PlayerStore player, IUiDispatcher ui)
    {
        this.player = player;
        this.ui = ui;
        player.PropertyChanged += OnPlayerChanged;
        Refresh();
    }

    // MARK: What it shows

    /// <summary>"For FiiO Q7": whose settings these are; null while the output isn't known.</summary>
    [ObservableProperty]
    public partial string? Heading { get; private set; }

    /// <summary>The panel's title: <see cref="Heading"/>, else "Enhancers".</summary>
    [ObservableProperty]
    public partial string HeadingText { get; private set; } = "";

    /// <summary>The other outputs with settings of their own, to copy from (none: no "Copy from…").</summary>
    [ObservableProperty]
    public partial IReadOnlyList<DspSource> Others { get; private set; } = [];

    [ObservableProperty]
    public partial bool HasOthers { get; private set; }

    /// <summary>
    /// The output is in Bit-perfect mode, which passes all of this by: the panel says only that,
    /// what is kept for when it is off (<see cref="BypassedHelp"/>), and the way out.
    /// </summary>
    [ObservableProperty]
    public partial bool Bypassed { get; private set; }

    [ObservableProperty]
    public partial string BypassedHelp { get; private set; } = "";

    [ObservableProperty]
    public partial IReadOnlyList<string> UpsampleChoices { get; private set; } = [];

    /// <summary>The same choices without "to" ("192 kHz"), for when the long ones don't fit in the row.</summary>
    [ObservableProperty]
    public partial IReadOnlyList<string> UpsampleShortChoices { get; private set; } = [];

    [ObservableProperty]
    public partial int UpsampleIndex { get; private set; }

    [ObservableProperty]
    public partial string UpsamplingHelp { get; private set; } = "";

    /// <summary>While DSD output is on, the rate chosen here gives way to the DSD rate.</summary>
    [ObservableProperty]
    public partial string? DsdUpsamplingNote { get; private set; }

    /// <summary>The filter block: while upsampling or DSD output is on.</summary>
    [ObservableProperty]
    public partial bool ShowsFilter { get; private set; }

    [ObservableProperty]
    public partial IReadOnlyList<Choice> Filters { get; private set; } = [];

    [ObservableProperty]
    public partial int FilterIndex { get; private set; }

    /// <summary>The length is chosen for the linear and minimum-phase filters.</summary>
    [ObservableProperty]
    public partial bool HasLength { get; private set; }

    [ObservableProperty]
    public partial IReadOnlyList<string> Lengths { get; private set; } = [];

    [ObservableProperty]
    public partial int LengthIndex { get; private set; }

    [ObservableProperty]
    public partial string LengthHelp { get; private set; } = "";

    /// <summary>"Processor load: 7% of one core", under the filter (or under DSD output while that plays).</summary>
    [ObservableProperty]
    public partial string? FilterLoad { get; private set; }

    [ObservableProperty]
    public partial string? FilterNotice { get; private set; }

    [ObservableProperty]
    public partial IReadOnlyList<string> DsdChoices { get; private set; } = [];

    [ObservableProperty]
    public partial int DsdIndex { get; private set; }

    /// <summary>DSD output is chosen: its help, the modulator and its notes show.</summary>
    [ObservableProperty]
    public partial bool DsdOn { get; private set; }

    [ObservableProperty]
    public partial string DsdHelp { get; private set; } = "";

    [ObservableProperty]
    public partial IReadOnlyList<Choice> Modulators { get; private set; } = [];

    [ObservableProperty]
    public partial int ModulatorIndex { get; private set; }

    [ObservableProperty]
    public partial string? DsdLoad { get; private set; }

    [ObservableProperty]
    public partial string? DsdNotice { get; private set; }

    [ObservableProperty]
    public partial IReadOnlyList<string> CrossfeedChoices { get; private set; } = [];

    [ObservableProperty]
    public partial int CrossfeedIndex { get; private set; }

    /// <summary>The equalizer's preset on this output, or "Off".</summary>
    [ObservableProperty]
    public partial string EqLine { get; private set; } = "";

    /// <summary>"and convolution with “Room”", while an impulse response is loaded.</summary>
    [ObservableProperty]
    public partial string? IrLine { get; private set; }

    [ObservableProperty]
    public partial IReadOnlyList<string> LevelChoices { get; private set; } = [];

    [ObservableProperty]
    public partial int LevelIndex { get; private set; }

    /// <summary>How much of the library is measured, the tags, and what can be done about them.</summary>
    [ObservableProperty]
    public partial IReadOnlyList<LevellingLine> Levelling { get; private set; } = [];

    /// <summary>Writing into the files is asked about first: the question, while it is asked.</summary>
    [ObservableProperty]
    public partial string? TagsQuestion { get; private set; }

    [ObservableProperty]
    public partial bool PeakHeadroom { get; private set; }

    [ObservableProperty]
    public partial bool Headroom { get; private set; }

    [ObservableProperty]
    public partial bool RestoreHighs { get; private set; }

    [ObservableProperty]
    public partial string Footer { get; private set; } = "";

    /// <summary>The footer says why bit-perfect is off (violet), else that the signal is untouched (brass).</summary>
    [ObservableProperty]
    public partial bool FooterProcessing { get; private set; }

    /// <summary>The library as last measured (null: not asked, or the core didn't say).</summary>
    public LoudnessStatus? Loudness { get; private set; }

    private DspSettings Settings => player.Dsp;

    private Strings S => player.Strings;

    private void OnPlayerChanged(object? sender, PropertyChangedEventArgs e)
    {
        if (e.PropertyName is nameof(PlayerStore.Strings) or nameof(PlayerStore.Dsp) or nameof(PlayerStore.Device)
            or nameof(PlayerStore.Selected) or nameof(PlayerStore.Devices) or nameof(PlayerStore.EqName) or nameof(PlayerStore.Ir)
            or nameof(PlayerStore.FilterStepped) or nameof(PlayerStore.DsdStepped) or nameof(PlayerStore.Now)
            or nameof(PlayerStore.Status) or nameof(PlayerStore.Testing) or nameof(PlayerStore.BitPerfectModeOn))
        {
            Refresh();
        }
        if (e.PropertyName == nameof(PlayerStore.Dsp))
        {
            KeepPolling();
        }
    }

    private void Refresh()
    {
        var s = S;
        var d = Settings;
        // What plays, unless it is the channel check (no track: its signal says nothing of the processing).
        var signal = player.Testing ? null : player.Now?.Signal;
        Heading = player.DspDeviceName is { } name ? s.T("enh.forDevice", ("device", s.DeviceLabel(name))) : null;
        HeadingText = string.IsNullOrEmpty(Heading) ? s.T("enh.dialog") : Heading;
        var others = player.DspOthers;
        if (!others.SequenceEqual(Others))
        {
            Others = others;
        }
        Bypassed = player.BitPerfectModeOn;
        BypassedHelp = Bypassed ? BitPerfectMode.BypassedHelp(s, d, player.EqName) : "";
        // (Not in Bit-perfect mode: what is kept for the output stays as the banner says.)
        HasOthers = others.Count > 0 && !Bypassed;

        upsampleValues = Enhancers.UpsampleChoices(player.Device, d.UpsampleKhz);
        Set(UpsampleChoices, [.. upsampleValues.Select(v => v is double khz ? s.T("enh.upTo", ("rate", s.Num(khz))) : s.T("enh.offShort"))], v => UpsampleChoices = v);
        Set(UpsampleShortChoices, [.. upsampleValues.Select(v => v is double khz ? $"{s.Num(khz)} {s.T("unit.khz")}" : s.T("enh.offShort"))], v => UpsampleShortChoices = v);
        UpsampleIndex = IndexOf(upsampleValues, d.UpsampleKhz);
        UpsamplingHelp = s.T("enh.upsamplingHelp", ("a", s.Num(44.1, 1)), ("b", s.Num(352.8, 1)));
        DsdUpsamplingNote = d.DsdOut is null ? null : s.T("enh.dsdUpsampling");

        ShowsFilter = Enhancers.ShowsFilter(d);
        Set(Filters, [.. Enhancers.Filters.Select(f => FilterChoice(s, f))], v => Filters = v);
        FilterIndex = IndexOf(Enhancers.Filters, d.UpsampleFilter);
        HasLength = Enhancers.HasLength(d);
        Set(Lengths, [.. Enhancers.Taps.Select(t => s.T($"enh.len.{t}"))], v => Lengths = v);
        LengthIndex = Math.Max(0, IndexOf(Enhancers.Taps, d.UpsampleTaps));
        LengthHelp = s.Sentences(
            s.T("enh.lengthHelp", ("a", s.Num(Enhancers.TransitionHz(65536))), ("b", s.Num(Enhancers.TransitionHz(1_048_576), 1)), ("rate", s.Num(44.1, 1))),
            d.UpsampleFilter == UpsampleFilter.Linear && d.UpsampleTaps == 1_048_576 ? s.T("enh.lengthAhead") : null);
        string? load = Enhancers.LoadPercent(signal, player.Status.Load) is double pct ? Enhancers.LoadText(s, pct) : null;
        FilterLoad = signal?.DsdOut is null ? load : null;
        DsdLoad = signal?.DsdOut is null ? null : load;
        FilterNotice = Enhancers.FilterNotice(s, player.FilterStepped, d);

        Set(DsdChoices, [.. Enhancers.DsdOut.Select(v => v is int rate ? $"DSD{rate}" : s.T("enh.offShort"))], v => DsdChoices = v);
        DsdIndex = IndexOf(Enhancers.DsdOut, d.DsdOut);
        DsdOn = d.DsdOut is not null;
        DsdHelp = s.Sentences(s.T("enh.dsdHelp"), s.T("enh.dsdNeeds"));
        int rateNow = d.DsdOut ?? 64;
        Set(Modulators, [.. Enhancers.DsdOrders.Select(o => new Choice(s.T($"enh.modulator.{o}"), s.T($"enh.modulator.{o}Help", ("db", s.Num(Enhancers.DsdSnr(rateNow, o))))))], v => Modulators = v);
        ModulatorIndex = Math.Max(0, IndexOf(Enhancers.DsdOrders, d.DsdOrder));
        DsdNotice = Enhancers.DsdNotice(s, player.DsdStepped, d, signal);

        Set(CrossfeedChoices, [.. Enhancers.Crossfeeds.Select(c => c is { } cf ? s.T($"enh.cf.{cf.Name()}") : s.T("enh.offShort"))], v => CrossfeedChoices = v);
        CrossfeedIndex = IndexOf(Enhancers.Crossfeeds, d.Crossfeed);

        EqLine = player.EqName ?? s.T("enh.offShort");
        IrLine = player.Ir is { } ir ? s.T("enh.convolutionWith", ("name", ir.Name)) : null;

        Set(LevelChoices, [.. Enhancers.Levels.Select(l => l is { } mode ? s.T($"enh.level.{mode.ToString().ToLowerInvariant()}") : s.T("enh.offShort"))], v => LevelChoices = v);
        LevelIndex = IndexOf(Enhancers.Levels, d.Level);
        RefreshLevelling();

        PeakHeadroom = d.PeakHeadroom;
        Headroom = d.Headroom;
        RestoreHighs = d.RestoreHighs;
        Footer = Enhancers.Footer(s, d, player.EqName);
        FooterProcessing = Enhancers.FooterKey(d, player.EqName) == "enh.footerOn";
    }

    private static Choice FilterChoice(Strings s, UpsampleFilter? f)
    {
        string key = f?.ToString().ToLowerInvariant() ?? "standard";
        return new Choice(s.T($"enh.filter.{key}"), s.T($"enh.filter.{key}Help"));
    }

    private void RefreshLevelling()
    {
        var lines = Enhancers.LevellingLines(S, Loudness);
        if (!lines.SequenceEqual(Levelling))
        {
            Levelling = lines;
        }
        bool offered = lines.Any(l => l.Action == LevellingAction.WriteTags);
        TagsQuestion = TagsQuestion is not null && offered && Loudness is { } l ? S.T("enh.tagsConfirm", ("count", S.Num(l.Untagged))) : null;
    }

    /// <summary>A list of words made again only when its words change (a list set anew loses the keyboard's place).</summary>
    private static void Set<T>(IReadOnlyList<T> now, IReadOnlyList<T> next, Action<IReadOnlyList<T>> set)
    {
        if (!now.SequenceEqual(next))
        {
            set(next);
        }
    }

    private static int IndexOf<T>(IReadOnlyList<T> list, T value)
    {
        for (int i = 0; i < list.Count; i++)
        {
            if (EqualityComparer<T>.Default.Equals(list[i], value))
            {
                return i;
            }
        }
        return -1;
    }

    // MARK: Picks

    /// <summary>A setting changed: sent, and kept as the output's own (a pick that is already so sends nothing).</summary>
    private Task Apply(DspSettings next) => next == Settings ? Task.CompletedTask : player.ApplyDspAsync(next);

    public Task PickUpsample(int index) =>
        index >= 0 && index < upsampleValues.Count ? Apply(Settings with { UpsampleKhz = upsampleValues[index] }) : Task.CompletedTask;

    public Task PickFilter(int index) =>
        index >= 0 && index < Enhancers.Filters.Count ? Apply(Settings with { UpsampleFilter = Enhancers.Filters[index] }) : Task.CompletedTask;

    public Task PickLength(int index) =>
        index >= 0 && index < Enhancers.Taps.Count ? Apply(Settings with { UpsampleTaps = Enhancers.Taps[index] }) : Task.CompletedTask;

    public Task PickDsd(int index) =>
        index >= 0 && index < Enhancers.DsdOut.Count ? Apply(Settings with { DsdOut = Enhancers.DsdOut[index] }) : Task.CompletedTask;

    public Task PickModulator(int index) =>
        index >= 0 && index < Enhancers.DsdOrders.Count ? Apply(Settings with { DsdOrder = Enhancers.DsdOrders[index] }) : Task.CompletedTask;

    public Task PickCrossfeed(int index) =>
        index >= 0 && index < Enhancers.Crossfeeds.Count ? Apply(Settings with { Crossfeed = Enhancers.Crossfeeds[index] }) : Task.CompletedTask;

    public Task PickLevel(int index) =>
        index >= 0 && index < Enhancers.Levels.Count ? Apply(Settings with { Level = Enhancers.Levels[index] }) : Task.CompletedTask;

    public Task SetPeakHeadroom(bool on) => Apply(Settings with { PeakHeadroom = on });

    public Task SetHeadroom(bool on) => Apply(Settings with { Headroom = on });

    public Task SetRestoreHighs(bool on) => Apply(Settings with { RestoreHighs = on });

    /// <summary>The banner's way out: Bit-perfect mode off for the output, its processing back.</summary>
    public void TurnBitPerfectOff() => player.SetBitPerfectMode(false);

    /// <summary>Another output's processing (not its EQ), for the picked one.</summary>
    public Task CopyFrom(string key) => player.CopyDspAsync(key);

    // MARK: Volume levelling

    /// <summary>The panel opened or closed: how much of the library is measured is asked while it is open.</summary>
    public void SetOpen(bool on)
    {
        open = on;
        if (on)
        {
            Refresh();
        }
        else
        {
            TagsQuestion = null;
        }
        KeepPolling();
    }

    /// <summary>A line's button: measuring started or stopped, the tags written (asked about first) or stopped.</summary>
    public async Task Act(LevellingAction action)
    {
        switch (action)
        {
            case LevellingAction.Measure or LevellingAction.StopMeasuring:
                await player.MeasureLibraryAsync(action == LevellingAction.Measure);
                break;
            case LevellingAction.WriteTags when Loudness is { } l:
                TagsQuestion = S.T("enh.tagsConfirm", ("count", S.Num(l.Untagged)));
                return;
            case LevellingAction.StopTags:
                await player.WriteLoudnessTagsAsync(false);
                break;
            default:
                return;
        }
        await RefreshLoudnessAsync();
    }

    /// <summary>The question answered: the tags are written.</summary>
    public async Task ConfirmTags()
    {
        TagsQuestion = null;
        await player.WriteLoudnessTagsAsync(true);
        await RefreshLoudnessAsync();
    }

    public void CancelTags() => TagsQuestion = null;

    /// <summary>Asks the core how much of the library is measured now.</summary>
    public async Task RefreshLoudnessAsync()
    {
        Loudness = await player.LoudnessStatusAsync();
        RefreshLevelling();
    }

    private void KeepPolling()
    {
        bool wanted = open;
        if (wanted == (polling is not null))
        {
            return;
        }
        polling?.Cancel();
        polling = null;
        if (wanted)
        {
            polling = new CancellationTokenSource();
            _ = PollAsync(polling.Token);
        }
    }

    private async Task PollAsync(CancellationToken token)
    {
        while (!token.IsCancellationRequested)
        {
            await RefreshLoudnessAsync();
            try
            {
                await Task.Delay(Loudness?.PollEvery ?? TimeSpan.FromSeconds(4), token).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                return;
            }
            await ui.Resume();
        }
    }
}
