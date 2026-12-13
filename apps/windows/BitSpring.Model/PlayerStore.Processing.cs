using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

// The player's side of the Enhancers panel, the output panel's switches and the playback
// settings: what the web page keeps beside them (+page.svelte), so the panels only show it.
public sealed partial class PlayerStore
{
    /// <summary>The core's last automatic filter step taken over (its seq).</summary>
    private long? filterStepSeen;
    /// <summary>The same for the DSD output.</summary>
    private long? dsdStepSeen;
    /// <summary>DoP as it stood for the output picked, and that output: a change restarts a DSD track.</summary>
    private bool lastDop;
    private string lastDopDevice;

    /// <summary>The filter an automatic step down left on, until the listener picks one: the panel says why it changed.</summary>
    [ObservableProperty]
    public partial FilterStepped? FilterStepped { get; private set; }

    /// <summary>The same for the DSD output.</summary>
    [ObservableProperty]
    public partial DsdStepped? DsdStepped { get; private set; }

    /// <summary>The picked output's impulse response, as the core read it (null: none).</summary>
    [ObservableProperty]
    public partial IrInfo? Ir { get; private set; }

    /// <summary>The left and right channel check plays: it isn't a track, and it ends by itself.</summary>
    [ObservableProperty]
    public partial bool Testing { get; private set; }

    /// <summary>Short fades at pause, seek and stop (on unless switched off).</summary>
    [ObservableProperty]
    public partial bool Fades { get; private set; }

    /// <summary>Tracks of different albums cross into each other over this many seconds; 0 is off.</summary>
    [ObservableProperty]
    public partial double Crossfade { get; private set; }

    /// <summary>The picked output's name for the panel's "for" line: the list's, else as kept with its settings; null when neither says.</summary>
    public string? DspDeviceName =>
        Devices.FirstOrDefault(d => d.Uid == Selected)?.Name
        ?? (dspByDevice.TryGetValue(SelectedKey, out var e) ? Enhancers.StoredOutputName(SelectedKey, e.Name) : null);

    /// <summary>The other outputs with processing of their own, to copy from.</summary>
    public IReadOnlyList<DspSource> DspOthers => Enhancers.OtherOutputs(dspByDevice, SelectedKey, Strings);

    /// <summary>Copies another output's processing (not its EQ) to the picked one.</summary>
    public Task CopyDspAsync(string key) =>
        dspByDevice.TryGetValue(key, out var from) ? ApplyDspAsync(from.Settings) : Task.CompletedTask;

    /// <summary>
    /// DoP on or off for the picked output. A track playing restarts at its place when it needs to:
    /// a DSD file, or any while DSD output is chosen (it goes as DoP too).
    /// </summary>
    public void SetDop(bool on)
    {
        if (on == Dop)
        {
            return;
        }
        string key = SelectedKey;
        if (on)
        {
            dopDevices.Add(key);
        }
        else
        {
            dopDevices.RemoveAll(k => k == key);
        }
        settings.Put("dopDevices", dopDevices);
        OnPropertyChanged(nameof(Dop));
        DopChanged();
    }

    /// <summary>
    /// After a change of DoP or of output: on the same output, the track playing restarts in
    /// place where DoP matters to it. Not on a switch of output, which restarts the track itself
    /// once that output's settings are in.
    /// </summary>
    private void DopChanged()
    {
        bool sameDevice = Selected == lastDopDevice;
        lastDopDevice = Selected;
        if (Dop == lastDop)
        {
            return;
        }
        lastDop = Dop;
        OnPropertyChanged(nameof(Dop));
        if (sameDevice && Status.HasLiveSignal && !Testing && q.Index >= 0 && (Now?.Signal.DsdRate is not null || Dsp.DsdOut is not null))
        {
            _ = PlayIndexNowAsync(q.Index, PositionNow(), Status.Paused);
        }
    }

    /// <summary>Fades at pause, seek and stop on or off, from now on.</summary>
    public void SetFades(bool on)
    {
        Fades = on;
        settings.Put("fades", on);
        Quietly(api.SetFadesAsync(on));
    }

    /// <summary>Crossfade over <paramref name="secs"/> seconds between albums; 0 switches it off.</summary>
    public void SetCrossfade(double secs)
    {
        Crossfade = secs;
        settings.Put("crossfade", secs);
        Quietly(api.SetCrossfadeAsync(secs));
    }

    /// <summary>
    /// Plays the left and right channel check on the picked output: a few seconds of tones
    /// instead of the track, which comes back from its start when the check ends.
    /// </summary>
    public async Task ChannelTestAsync()
    {
        await BitPerfectSentAsync();
        if (Selected.Length == 0)
        {
            return;
        }
        // Numbered as the starts are: a track still opening, asked for before the check, never
        // begins over it, nor has its answer shown in its place. That track is the one the check
        // gives way to when it ends, from its start (as it would have, started a moment sooner).
        int mine = ++playSeq;
        string? clicked = Loading && starting >= 0 && starting < q.Paths.Count ? q.Paths[starting] : null;
        int clickedAt = starting;
        starting = -1;
        Loading = false;
        // The place in the music is kept as it is now: while the check plays, what the core says
        // is the check's, and nothing is kept from it (Keep).
        Keep();
        try
        {
            var signal = await OnUi(api.ChannelTestAsync(Selected, mine));
            if (mine != playSeq)
            {
                return;
            }
            testFrom = statusAsks;
            Testing = true;
            Error = null;
            Now = new NowPlaying
            {
                Path = "",
                Title = Strings.T("test.title"),
                Artist = Strings.T("test.subtitle"),
                Duration = 3,
                DeviceName = DeviceName,
                Signal = signal,
                Rev = knownRev,
            };
            if (clicked is not null && clickedAt < q.Paths.Count && q.Paths[clickedAt] == clicked)
            {
                waiting = null;
                SetIndex(clickedAt);
            }
        }
        catch (Exception e)
        {
            if (mine == playSeq)
            {
                Error = new UiError("err.test", null, PlayerApi.EngineErrorOf(e));
            }
            return;
        }
        PollNow();
    }

    /// <summary>The volume of the picked output as the core has it (null: none to show).</summary>
    public async Task<OutputVolume?> OutputVolumeAsync()
    {
        if (Selected.Length == 0)
        {
            return null;
        }
        try
        {
            return await OnUi(api.OutputVolumeAsync(Selected));
        }
        catch (Exception)
        {
            return null;
        }
    }

    /// <summary>Sets the picked output's volume, 0 to 100.</summary>
    public Task SetOutputVolumeAsync(int volume) => SetOutputVolumeAsync(Selected, volume);

    /// <summary>Sets output <paramref name="uid"/>'s volume, 0 to 100 (a level picked for it, sent after another was picked).</summary>
    public Task SetOutputVolumeAsync(string uid, int volume) =>
        uid.Length == 0 ? Task.CompletedTask : QuietlyAsync(api.SetOutputVolumeAsync(uid, Math.Clamp(volume, 0, 100)));

    /// <summary>How much of the library volume levelling has measured, and its runs; null when the core doesn't say.</summary>
    public async Task<LoudnessStatus?> LoudnessStatusAsync()
    {
        try
        {
            return await OnUi(api.LoudnessStatusAsync());
        }
        catch (Exception)
        {
            return null;
        }
    }

    /// <summary>Starts or stops measuring the library's tracks not measured yet.</summary>
    public Task MeasureLibraryAsync(bool start) => QuietlyAsync(api.LoudnessAnalyzeAsync(start));

    /// <summary>Starts or stops writing the measured loudness into the files' tags.</summary>
    public Task WriteLoudnessTagsAsync(bool start) => QuietlyAsync(api.LoudnessWriteTagsAsync(start));

    /// <summary>
    /// The processor couldn't keep up and the core moved to a cheaper upsampling filter, already
    /// playing: taken into the settings of the output it played on, as they are kept (not sent
    /// back: nothing to restart). The panel says why only when that output is the picked one.
    /// </summary>
    private void AdoptFilterStep(FilterStep? step)
    {
        if (step is null || step.Seq == filterStepSeen)
        {
            return;
        }
        filterStepSeen = step.Seq;
        var cur = StoredDspOf(step.DeviceKey);
        StoreDsp(step.DeviceKey, cur with
        {
            UpsampleFilter = step.Filter,
            UpsampleTaps = step.Taps is 65536 or 1_048_576 ? step.Taps.Value : cur.UpsampleTaps,
        }, byUser: false);
        if (step.DeviceKey == SelectedKey)
        {
            FilterStepped = new FilterStepped(step.Filter, step.Taps);
        }
        nowStale = true;
        Refresh();
    }

    /// <summary>The same for the DSD output: the core went to a lower rate, the 5th-order modulator, or PCM.</summary>
    private void AdoptDsdStep(DsdStep? step)
    {
        if (step is null || step.Seq == dsdStepSeen)
        {
            return;
        }
        dsdStepSeen = step.Seq;
        var cur = StoredDspOf(step.DeviceKey);
        // A lower rate keeps the modulator, so a change of order means the order was the step.
        // What played before tells it (with the setting, for a step taken while no screen was up).
        int before = Now?.Signal.DsdOutOrder ?? cur.DsdOrder;
        string kind = step.DsdOut is null ? "off" : step.Order is int o && o != before ? "order" : "rate";
        int? dsdOut = step.DsdOut is 64 or 128 or 256 ? step.DsdOut : null;
        StoreDsp(step.DeviceKey, cur with { DsdOut = dsdOut, DsdOrder = step.Order is 5 or 7 ? step.Order.Value : cur.DsdOrder }, byUser: false);
        if (step.DeviceKey == SelectedKey)
        {
            DsdStepped = new DsdStepped(dsdOut, step.Order, kind);
        }
        nowStale = true;
        Refresh();
    }
}
