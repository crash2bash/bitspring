using System.Text.Json;

namespace BitSpring.Model;

// A DAC or headphones plugged in or pulled out (OutputPlug.cs; the Apple app's PlayerStore,
// "Outputs"): the music moves to what was plugged in, and pauses when its output goes.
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

    /// <summary>Bumped on every plug and every output picked by hand: a plug still waiting for its output gives way to whatever came after it.</summary>
    private int plugs;

    /// <summary>The latest switch of output, until what plays has moved.</summary>
    private Task switching = Task.CompletedTask;

    /// <summary>The output the last track started here plays on.</summary>
    private string playedOn = "";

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
    /// processing. Not during a blind test, nor the channel check.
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
        // (The one picked is among them: it was left behind, and is back. That is the choice,
        // whatever other outputs came with it.)
        if (arrived.Count == 0 || arrived.Contains(Selected))
        {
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
        // (Not changed by the listener: a settings import still owed may set the output.)
        var (from, i, at, paused) = (Selected, q.Index, PositionNow(), Status.Paused);
        bool live = Status.HasLiveSignal && q.Index >= 0;
        SelectOutput(plugged.Uid, byUser: false);
        await OnUi(switching);
        // Listed, but it wouldn't open (another app has it, say), and the track had to end for the
        // try: the music goes on where it was. Nobody asked for this output by name.
        if (!live || playedOn == plugged.Uid || Selected != plugged.Uid || mine != plugs || Loading || Testing || InBlindTest)
        {
            return;
        }
        await CatchUpQuietlyAsync();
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
    private void PickAgainOnceBack()
    {
        if (leftBehind is not { } back)
        {
            return;
        }
        if (Selected != standIn)
        {
            leftBehind = null;
        }
        else if (!InBlindTest && Devices.FirstOrDefault(d => d.Uid == back) is { } d
            && OutputPlug.ComesBack(d, Devices.FirstOrDefault(o => o.Uid == Selected), Playing) is { } again)
        {
            leftBehind = null;
            if (again)
            {
                SelectOutput(back, byUser: false);
            }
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
