using System.Text.Json;
using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

// A DAC or headphones plugged in or pulled out (OutputPlug.cs; the Apple app's PlayerStore,
// "Outputs"): the music moves to what was plugged in, playing on there if the listener wants that
// ("Play when headphones are connected"), and pauses when its output goes.
public sealed partial class PlayerStore
{
    /// <summary>How long to wait for an output plugged in to be listed, before each look.</summary>
    private static readonly TimeSpan[] PlugWaits = [TimeSpan.Zero, TimeSpan.FromMilliseconds(500), TimeSpan.FromSeconds(1), TimeSpan.FromSeconds(2)];

    /// <summary>The start (<see cref="LoadAsync"/>) has the outputs, their settings and the queue.</summary>
    private readonly TaskCompletionSource loaded = new();

    /// <summary>The picked output that went away: listed again, it is picked again, while <see cref="standIn"/> (the default that took its place) is still the one picked.</summary>
    private string? leftBehind;
    private string? standIn;

    /// <summary>The pause of what played on an output that went.</summary>
    private Task? pausing;

    /// <summary>The move back to the output left behind (<see cref="PickAgainOnceBackAsync"/>), until what plays is there.</summary>
    private Task comingBack = Task.CompletedTask;

    /// <summary>Music paused or stopped plays on at an output plugged in (<c>playOnPlug</c>, off unless switched on).</summary>
    [ObservableProperty]
    public partial bool PlayOnPlug { get; private set; }

    /// <summary>"Play when headphones are connected" on or off, from the next plug on.</summary>
    public void SetPlayOnPlug(bool on)
    {
        PlayOnPlug = on;
        settings.Put("playOnPlug", on);
    }

    /// <summary>Bumped on every plug and every output picked by hand: a plug still waiting for its output gives way to whatever came after it.</summary>
    private int plugs;

    /// <summary>The latest switch of output, until what plays has moved.</summary>
    private Task switching = Task.CompletedTask;

    /// <summary>The output the last track started here plays on, and whether in exclusive mode.</summary>
    private string playedOn = "";
    private bool playedAlone;

    /// <summary>The output that last refused a track.</summary>
    private string refusedOn = "";

    /// <summary>What the latest switch of output started again there: the entry, its place, paused or not.</summary>
    private (int Index, double At, bool Paused)? tried;

    /// <summary>A look at the outputs is due after a headset's call (<see cref="LookAgainAfterCallAsync"/>).</summary>
    private bool callLook;
    private static readonly TimeSpan CallWait = TimeSpan.FromSeconds(3);

    /// <summary>The outputs changed during a blind test: looked at once it is over.</summary>
    private bool outputsMissed;

    /// <summary>The output a blind test took the player on (or one picked by hand since).</summary>
    private string testOutput = "";

    /// <summary>Reads of the outputs asked for so far, and the one <see cref="Devices"/> came from.</summary>
    private int deviceAsks, devicesFrom;

    private static OutputsChange? ReadOutputs(string json)
    {
        try
        {
            return JsonSerializer.Deserialize(json, ModelJson.Default.OutputsChange);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    /// <summary>
    /// The system's outputs changed (the core's <c>outputs</c>): the list follows at once, and
    /// what plays moves to a DAC or headphones among the <paramref name="arrived"/>
    /// (<see cref="OutputPlug.Plugged"/>), at its place, paused if it was, with that output's own
    /// processing. Not during a blind test, nor the channel check. With <see cref="PlayOnPlug"/>
    /// what was paused then plays there.
    /// </summary>
    internal async Task OutputsChangedAsync(IReadOnlyList<string> arrived)
    {
        if (arrived.Count > 0)
        {
            plugs++;
        }
        int mine = plugs;
        await OnUi(loaded.Task);
        // (An output left behind may be on its way back, listed a little later: looked for as one
        // plugged in is.)
        foreach (var wait in PlugWaits)
        {
            if (wait > TimeSpan.Zero)
            {
                await OnUi(Task.Delay(wait));
            }
            await TrackOpenedAsync();
            if (InBlindTest)
            {
                outputsMissed = true;
                return;
            }
            bool read = await RefreshDevicesAsync();
            if (arrived.Count == 0)
            {
                if (read && leftBehind is null)
                {
                    return;
                }
                continue;
            }
            if (mine != plugs)
            {
                return;
            }
            if (arrived.All(uid => Devices.Any(d => d.Uid == uid)))
            {
                break;
            }
        }
        if (arrived.Count == 0)
        {
            return;
        }
        // (The one picked is among them: it was left behind, and is back. That is the choice,
        // whatever other outputs came with it.)
        if (arrived.Contains(Selected))
        {
            string back = Selected;
            await OnUi(comingBack);
            // (Or it stands in for one that went at the same moment.)
            await OnUi(switching);
            await PlayOnPlugAsync(back, mine);
            return;
        }
        await TrackOpenedAsync();
        // (Its place now: with no window on screen the last look can be long past.)
        await CatchUpQuietlyAsync();
        if (mine != plugs || Loading || Testing || InBlindTest || OutputPlug.Plugged(arrived, Devices, Selected) is not { } plugged)
        {
            return;
        }
        leftBehind = null;
        await MoveByItselfAsync(plugged.Uid);
        await PlayOnPlugAsync(plugged.Uid, mine);
    }

    /// <summary>
    /// Output <paramref name="uid"/> was plugged in (the plug numbered <paramref name="mine"/>)
    /// and is the one picked: with <see cref="PlayOnPlug"/>, what is paused or stopped plays on
    /// there, once the track has moved. Not if it couldn't be opened there, or another output was
    /// picked meanwhile.
    /// </summary>
    private async Task PlayOnPlugAsync(string uid, int mine)
    {
        // (An output that is back is picked again whatever it is; only headphones and DACs start
        // the music.)
        bool There() => mine == plugs && Selected == uid && Devices.Any(d => d.Uid == uid && OutputPlug.PlaysWhenPlugged(d));
        if (!PlayOnPlug || !There())
        {
            return;
        }
        await TrackOpenedAsync();
        await CatchUpQuietlyAsync();
        // (A track still loaded that wasn't opened on this output is another's.)
        if (!There() || !PausedOnQueue() || (Status.HasLiveSignal && playedOn != uid))
        {
            return;
        }
        await OnRemoteAsync(new RemoteCommand { Kind = "resume" });
        // (Pulled out while the track was being opened, which nothing pauses: it must not go on
        // from the speakers. Another output picked meanwhile is the listener's.)
        if (!Devices.Any(d => d.Uid == uid))
        {
            await PauseForGoneOutputAsync();
        }
    }

    /// <summary>Something of the queue's is paused, stopped or waits to resume (not a queue played to its end, nor during a test).</summary>
    private bool PausedOnQueue() =>
        !Testing && !InBlindTest && !ended && !Loading && q.Index >= 0 && q.Index < q.Paths.Count
        && (waiting is not null || !Status.Active || (Status.Paused && !Status.Finished));

    /// <summary>
    /// Moves to output <paramref name="uid"/>, plugged in or back, which nobody asked for by name.
    /// Listed, it may still refuse to open (another app has it, say), and the track had to end for
    /// the try: the music then goes on where it was. (Only then: a move that found nothing left to
    /// take along, the track over meanwhile, leaves the output picked.)
    /// </summary>
    private async Task MoveByItselfAsync(string uid)
    {
        int mine = plugs;
        // (Not changed by the listener: a settings import still owed may set the output.)
        var (from, before) = (Selected, (Index: q.Index, At: PositionNow(), Status.Paused));
        bool live = Status.HasLiveSignal && q.Index >= 0 && !Testing;
        refusedOn = "";
        tried = null;
        SelectOutput(uid, byUser: false);
        await OnUi(switching);
        bool Ours() => refusedOn == uid && Selected == uid && mine == plugs && !Loading && !Testing && !InBlindTest;
        if (!live || !Ours())
        {
            return;
        }
        // (What the try itself took along: the music may have gone on, or paused, before it.)
        var (i, at, paused) = tried ?? before;
        await CatchUpQuietlyAsync();
        if (!Ours())
        {
            return;
        }
        SelectOutput(from, byUser: false);
        await OnUi(switching);
        if (!Status.HasLiveSignal && Selected == from && !Loading && !InBlindTest)
        {
            await PlayIndexNowAsync(i, at, paused);
        }
    }

    /// <summary>
    /// A track being opened goes to the output picked when it started: a switch of output waits
    /// for it (5 seconds at most), so that it moves that track, not the one before.
    /// </summary>
    private async Task TrackOpenedAsync()
    {
        for (int i = 0; i < 100 && Loading; i++)
        {
            await OnUi(Task.Delay(50));
        }
    }

    /// <summary>
    /// Pauses what plays: its output went. It stays paused on the output that takes over, and
    /// Play goes on there, as the listener chooses.
    /// </summary>
    private async Task PauseForGoneOutputAsync()
    {
        if (!Status.Active || Status.Finished || Testing || InBlindTest)
        {
            return;
        }
        await QuietlyAsync(api.SetPausedAsync(true));
        // (The place the core paused at, before the other output takes the track on from there.)
        try
        {
            await CatchUpAsync();
        }
        catch (Exception)
        {
            Status = Status with { Paused = true };
        }
    }

    /// <summary>
    /// The outputs were read: the one left behind is back, and the stand-in still picked: picked
    /// again. (Not under a blind test, which has the player: the look after it does it.)
    /// </summary>
    private async Task PickAgainOnceBackAsync()
    {
        if (leftBehind is not { } back)
        {
            return;
        }
        if (Selected == standIn && !InBlindTest && Devices.Any(d => d.Uid == back))
        {
            // (The music's place now: with no window on screen the last look can be long past.)
            await CatchUpQuietlyAsync();
        }
        if (leftBehind != back)
        {
            return;
        }
        if (Selected != standIn)
        {
            leftBehind = null;
        }
        else if (!InBlindTest && Devices.FirstOrDefault(d => d.Uid == back) is { } d)
        {
            if (OutputPlug.ComesBack(d, Devices.FirstOrDefault(o => o.Uid == Selected), Playing) is not { } again)
            {
                _ = LookAgainAfterCallAsync();
                return;
            }
            leftBehind = null;
            if (again)
            {
                comingBack = MoveByItselfAsync(back);
            }
        }
    }

    /// <summary>
    /// The headset left behind is back, but in a call (<see cref="OutputPlug.ComesBack"/>). Its end
    /// isn't told as an output coming or going: looked at again every few seconds until then.
    /// </summary>
    private async Task LookAgainAfterCallAsync()
    {
        if (callLook)
        {
            return;
        }
        callLook = true;
        await OnUi(Task.Delay(CallWait));
        callLook = false;
        // (A blind test has the player: the look after it does this.)
        if (InBlindTest)
        {
            outputsMissed = true;
        }
        else if (!await RefreshDevicesAsync() && leftBehind is not null)
        {
            _ = LookAgainAfterCallAsync();
        }
    }

    /// <summary>
    /// After a blind test (<see cref="AbxStore"/>), before what it interrupted plays on: outputs
    /// that went or came meanwhile. True when the output picked went: the music must then wait,
    /// paused.
    /// </summary>
    internal async Task<bool> LookAtOutputsMissedAsync()
    {
        if (outputsMissed)
        {
            outputsMissed = false;
            // (The test's sound is over: the status still says it plays.)
            await CatchUpQuietlyAsync();
            await RefreshDevicesAsync();
        }
        // (Any other look at the outputs may have come first and taken the default.)
        return Selected != testOutput;
    }
}
