using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

// The player's side of the equalizer: the EQ state the title bar, the Enhancers panel and the
// equalizer show (the web page keeps it beside the player, +page.svelte's `eqState`), the
// start-up adoption of an earlier version's EQ, and the headphone hint.
public sealed partial class PlayerStore
{
    /// <summary>The output picked at launch: an earlier version's one EQ goes to it.</summary>
    private readonly string launchDevice;
    /// <summary>Outputs (by settings key) not to offer headphone profiles for again.</summary>
    private readonly List<string> eqHintDismissed;
    /// <summary>The output the hint was last asked about, and how many times it was asked (a later question makes an earlier answer stale).</summary>
    private string? eqHintKey;
    private int eqHintAsked;

    /// <summary>The EQ state is in, an earlier version's EQ adopted: from now on an output without a binding has none.</summary>
    [ObservableProperty]
    public partial bool EqAdopted { get; private set; }

    /// <summary>
    /// The headphones the picked output is, when there are correction profiles for them and the
    /// EQ was never set up there (+page.svelte's <c>eqHint</c>): what the equalizer offers to
    /// search the profiles for. Null: nothing to offer.
    /// </summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(EqHintLine), nameof(HasEqHint))]
    public partial string? EqHint { get; private set; }

    /// <summary>The hint's words ("Found a profile for …?"); "" with none.</summary>
    public string EqHintLine => EqHint is { } model ? Strings.T("eqHint.text", ("model", model)) : "";

    public bool HasEqHint => EqHint is not null;

    /// <summary>
    /// What the web page does once the outputs are known: an earlier version's EQ goes to the
    /// output picked at launch, then the state is read.
    /// </summary>
    private async Task LoadEqAsync()
    {
        string uid = launchDevice.Length > 0 ? launchDevice : Selected;
        if (uid.Length > 0)
        {
            try
            {
                EqState = (await OnUi(api.EqAdoptAsync(uid))).State;
            }
            catch (Exception)
            {
                // (Read below all the same.)
            }
        }
        try
        {
            EqState = await OnUi(api.EqStateAsync());
        }
        catch (Exception)
        {
            // No EQ state: the title bar says what the output's own settings say.
        }
        EqAdopted = true;
        Refresh();
    }

    /// <summary>The EQ state read again (another screen, the remote, may have changed it).</summary>
    public async Task RefreshEqAsync()
    {
        try
        {
            EqState = await OnUi(api.EqStateAsync());
        }
        catch (Exception)
        {
            // (As it was.)
        }
    }

    /// <summary>
    /// The equalizer changed something (+page.svelte's <c>onstate</c> and <c>eqSignal</c>): its
    /// state for the summaries (the title bar, the Enhancers panel), and the new signal path when
    /// what plays restarted with it or its name changed.
    /// </summary>
    public void EqChanged(EqChanged changed)
    {
        EqState = changed.State;
        if (changed.Signal is not { } signal || Testing)
        {
            return;
        }
        signalSeq++;
        if (Now is { } now)
        {
            Now = now with { Signal = signal };
        }
        else
        {
            nowStale = true;
        }
        PollNow();
    }

    /// <summary>
    /// The picked output, when headphone profiles may be offered for it: in the list, on
    /// Bluetooth, its EQ never set up there (no binding, nothing it last played) and not declined.
    /// Only once the EQ state is in and adopted.
    /// </summary>
    public Device? EqHintFor
    {
        get
        {
            if (!EqAdopted || EqState is not { } eq || Devices.FirstOrDefault(d => d.Uid == Selected) is not { Transport: "Bluetooth" } d)
            {
                return null;
            }
            return eq.Devices.ContainsKey(d.Key) || eq.Last.ContainsKey(d.Key) || eqHintDismissed.Contains(d.Key) ? null : d;
        }
    }

    /// <summary>Not to offer headphone profiles for the output with settings key <paramref name="key"/> again.</summary>
    public void DismissEqHint(string key)
    {
        if (eqHintDismissed.Contains(key))
        {
            return;
        }
        eqHintDismissed.Add(key);
        settings.Put("eqHintDismissed", eqHintDismissed);
        Refresh();
    }

    /// <summary>Asks the core which headphones the picked output is, whenever that output changes (<see cref="Refresh"/>).</summary>
    private void FollowEqHint()
    {
        var d = EqHintFor;
        if (d?.Key == eqHintKey)
        {
            if (d is null)
            {
                EqHint = null;
            }
            return;
        }
        eqHintKey = d?.Key;
        EqHint = null;
        int seq = ++eqHintAsked;
        if (d is not null)
        {
            _ = AskEqHintAsync(d, seq);
        }
    }

    private async Task AskEqHintAsync(Device d, int seq)
    {
        string? model = null;
        try
        {
            model = await OnUi(api.EqSuggestAsync(d.Name, d.Transport));
        }
        catch (Exception)
        {
            // (No hint.)
        }
        if (seq == eqHintAsked && EqHintFor?.Key == d.Key)
        {
            EqHint = model;
        }
    }
}
