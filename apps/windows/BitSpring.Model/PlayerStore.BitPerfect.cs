using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

// Bit-perfect mode, per output (Android's PlayerState: bitPerfectOutputs, setBitPerfectMode,
// sendBitPerfect): which outputs are in it, kept in the settings and sent to the core, and what
// the panels show of it. The core does the rest (set_bit_perfect_outputs): it passes the
// output's processing, EQ, crossfade and fades by, and restarts what plays in place when its
// output comes in or leaves.
public sealed partial class PlayerStore
{
    /// <summary>The settings' key of the outputs in the mode (the other apps' too).</summary>
    private const string BitPerfectKey = "bitPerfectOutputs";

    /// <summary>The last send of the outputs in the mode: the next goes once it is answered, so the core has them in the order changed.</summary>
    private Task bitPerfectTurn = Task.CompletedTask;

    /// <summary>
    /// The first send at the start (<see cref="LoadAsync"/>) is over, whatever came of it: a track
    /// or the channel check waits for it, as it mustn't start with an output's processing that
    /// the mode passes by. (Done until the start begins: a store never loaded waits for nothing.)
    /// </summary>
    private Task bitPerfectSent = Task.CompletedTask;

    /// <summary>
    /// The outputs (settings keys) in Bit-perfect mode, saved as <c>bitPerfectOutputs</c>. The core
    /// passes their processing and EQ by while they are in it, and they are kept as they are, for
    /// when the mode is off again (see <see cref="BitPerfectMode.Offer"/>).
    /// </summary>
    [ObservableProperty]
    public partial IReadOnlyList<string> BitPerfectOutputs { get; private set; } = [];

    /// <summary>The picked output is in Bit-perfect mode (the output panel's switch, the Enhancers' banner).</summary>
    [ObservableProperty]
    public partial bool BitPerfectModeOn { get; private set; }

    /// <summary>
    /// The way to the mode, under the signal's verdict: something plays, not bit-perfect, on an
    /// output that can have the mode and isn't in it.
    /// </summary>
    [ObservableProperty]
    public partial bool OffersBitPerfectMode { get; private set; }

    /// <summary>
    /// The output picked, while it is listed: a network player not found yet has none. The mode
    /// goes by it, as the output panel's switch does, not by <see cref="Device"/> (which falls
    /// back to the system's default meanwhile: a switch shown there would act on another output).
    /// </summary>
    public Device? Picked => Devices.FirstOrDefault(d => d.Uid == Selected);

    partial void OnBitPerfectOutputsChanged(IReadOnlyList<string> value) => Refresh();

    /// <summary>The outputs in the mode as saved, those of this computer only while exclusive access is on (<see cref="BitPerfectMode.KeptWith"/>).</summary>
    private void LoadBitPerfect()
    {
        var saved = settings.StringList(BitPerfectKey);
        var kept = BitPerfectMode.KeptWith(saved, Exclusive, IsNetworkKey);
        if (kept.Count != saved.Count)
        {
            // (Not the listener's change: the app's, from what it found.)
            settings.Put(BitPerfectKey, kept.ToList(), ModelJson.Default.ListString, byUser: false);
        }
        BitPerfectOutputs = kept;
    }

    /// <summary>A network player's settings key: as the list says, else by the uid's kind (it may not be found yet).</summary>
    private bool IsNetworkKey(string key) => Devices.FirstOrDefault(d => d.SettingsKey == key)?.Network ?? IsNetworkUid(key);

    /// <summary>What the mode makes of the picked output, for <see cref="Refresh"/>.</summary>
    private void RefreshBitPerfect()
    {
        var picked = Picked;
        BitPerfectModeOn = picked is not null && BitPerfectOutputs.Contains(picked.SettingsKey);
        OffersBitPerfectMode = Now is not null && !Testing && !BitPerfectModeOn && SignalState != SignalState.BitPerfect
            && BitPerfectMode.Offer(picked).Possible();
    }

    /// <summary>At the start, before anything can start a track: the outputs in the mode to the core (a failure leaves its default, none).</summary>
    private void SendBitPerfectAtStart()
    {
        if (!bitPerfectSent.IsCompleted)
        {
            return;
        }
        bitPerfectSent = SendQuietlyAsync(BitPerfectOutputs);

        async Task SendQuietlyAsync(IReadOnlyList<string> keys)
        {
            try
            {
                await SendInTurn(keys, restart: true).ConfigureAwait(false);
            }
            catch (Exception)
            {
                // (The core's own default: no output in the mode.)
            }
        }
    }

    /// <summary>A track or the channel check starts only once the core has the outputs in the mode (<see cref="bitPerfectSent"/>).</summary>
    private async Task BitPerfectSentAsync()
    {
        if (!bitPerfectSent.IsCompleted)
        {
            await bitPerfectSent.ConfigureAwait(false);
            await ui.Resume();
        }
    }

    /// <summary>
    /// Bit-perfect mode on or off for the picked output, where it can be had
    /// (<see cref="BitPerfectMode.Offer"/>). On one of this computer's outputs it turns exclusive
    /// access on as well (off leaves it be). What plays there goes on in place without its
    /// processing, or with it again.
    /// </summary>
    public void SetBitPerfectMode(bool on)
    {
        if (Picked is not { } d)
        {
            return;
        }
        if (on && !BitPerfectMode.Offer(d).Possible())
        {
            return;
        }
        string key = d.SettingsKey;
        IReadOnlyList<string> next = on ? [.. BitPerfectOutputs.Where(k => k != key), key] : [.. BitPerfectOutputs.Where(k => k != key)];
        if (next.SequenceEqual(BitPerfectOutputs))
        {
            return;
        }
        BitPerfectOutputs = next;
        settings.Put(BitPerfectKey, next);
        bool exclusiveToo = on && !d.Network && !Exclusive;
        // What plays restarts once, exclusive, not shared first: the core's own restart is left
        // out where the switch to exclusive access restarts it (see SwitchOutputAsync).
        bool switchRestarts = exclusiveToo && !Testing && Status.HasLiveSignal && q.Index >= 0;
        // (Not if the mode left it meanwhile: exclusive access turned off again took it out.)
        _ = SendBitPerfectAsync(next, restart: !switchRestarts, then: () =>
        {
            if (exclusiveToo && BitPerfectOutputs.Contains(key))
            {
                PickExclusive(true);
            }
        });
    }

    /// <summary>
    /// Exclusive access turned off: this computer's outputs leave the mode (it is that access); a
    /// network player's stay. The core is told without a restart of its own, and
    /// <paramref name="then"/> (the switch to shared access, which restarts what plays once) runs
    /// after it has the mode off, so the track starts shared and processed, once. False when no
    /// output of this computer's was in the mode (nothing sent; <paramref name="then"/> not run).
    /// </summary>
    private bool LeaveBitPerfectWithoutExclusive(Action then)
    {
        var local = BitPerfectOutputs.Where(k => !IsNetworkKey(k)).ToList();
        if (local.Count == 0)
        {
            return false;
        }
        IReadOnlyList<string> next = [.. BitPerfectOutputs.Except(local)];
        BitPerfectOutputs = next;
        settings.Put(BitPerfectKey, next);
        _ = SendBitPerfectAsync(next, restart: false, then: then);
        return true;
    }

    /// <summary>
    /// The outputs in the mode to the core, in the order changed. What plays restarts there if its
    /// output came in or left (<paramref name="restart"/> false leaves that to the caller); a
    /// restart that failed says why, as a processing change does. <paramref name="then"/> runs
    /// after, on success or not.
    /// </summary>
    private async Task SendBitPerfectAsync(IReadOnlyList<string> next, bool restart, Action? then = null)
    {
        try
        {
            bool restarted = await OnUi(SendInTurn(next, restart)) is not null;
            if (next.SequenceEqual(BitPerfectOutputs))
            {
                // The signal as the core has it after the restart, for the track shown if that is
                // the one it restarted (one that began meanwhile has its own rev: the next poll
                // brings it, with this signal).
                var fresh = restarted ? await OnUi(api.NowPlayingAsync()) : null;
                if (fresh is not null && Now is { } n && fresh.Rev == n.Rev && !Testing)
                {
                    signalSeq++;
                    Now = n with { Signal = fresh.Signal };
                }
                if (Error?.Key == "err.dsp")
                {
                    Error = null;
                }
                if (restarted)
                {
                    PollNow();
                }
            }
        }
        catch (Exception e)
        {
            Error = new UiError("err.dsp", null, PlayerApi.EngineErrorOf(e));
        }
        // (After the core has the mode: the switch to exclusive access restarts what plays.)
        then?.Invoke();
    }

    /// <summary>One send, after the one before it has been answered (or failed).</summary>
    private Task<Signal?> SendInTurn(IReadOnlyList<string> keys, bool restart)
    {
        var before = bitPerfectTurn;
        var mine = After(before);
        bitPerfectTurn = mine.ContinueWith(_ => { }, CancellationToken.None, TaskContinuationOptions.ExecuteSynchronously, TaskScheduler.Default);
        return mine;

        async Task<Signal?> After(Task turn)
        {
            await turn.ConfigureAwait(false);
            return await api.SetBitPerfectOutputsAsync(keys, restart).ConfigureAwait(false);
        }
    }
}
