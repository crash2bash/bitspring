using System.Diagnostics;
using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

// The stars on the track on show, and what a blind test takes from the player and gives back
// (+page.svelte's `interrupted` and `endAbx`; the Apple app's handOver and resume).
public sealed partial class PlayerStore
{
    /// <summary>The UI thread the store lives on (the stores beside it come back to it after a command).</summary>
    public IUiDispatcher Ui => ui;

    /// <summary>How long ago the status was read: the position runs on from it.</summary>
    public TimeSpan SinceStatus => Stopwatch.GetElapsedTime(statusAt);

    /// <summary>The stars on the track on show, 0 to 5 (0: none).</summary>
    [ObservableProperty]
    public partial int Rating { get; private set; }

    /// <summary>The stars on the track on show (Stars.svelte: the same number again clears them).</summary>
    public Task SetRatingAsync(int stars)
    {
        if (!CanMark || Shown is not { } shown)
        {
            return Task.CompletedTask;
        }
        return Marks.SetRatingAsync(shown.Path, stars == Rating ? 0 : stars);
    }

    /// <summary>A blind test has the player: its keys are the test's, the marks wait.</summary>
    [ObservableProperty]
    public partial bool InBlindTest { get; private set; }

    partial void OnInBlindTestChanged(bool value) => Refresh();

    /// <summary>What a blind test starting now interrupts: the queue's track playing (not the channel check), where it is.</summary>
    public Interrupted? Interruption()
    {
        int i = Index;
        if (!Status.Active || Status.Finished || Testing || i < 0 || i >= Queue.Count)
        {
            return null;
        }
        return new Interrupted(Queue[i], i, PositionNow(), Status.Paused);
    }

    /// <summary>A blind test takes the player (<c>true</c>) or gives it back.</summary>
    public void HandOver(bool on)
    {
        InBlindTest = on;
        PollNow();
    }

    /// <summary>Plays on what a blind test interrupted, from where it was, paused if it was.</summary>
    public Task ResumeAsync(Interrupted was) => PlayIndexNowAsync(was.Index, was.Position, was.Paused);

    private async Task BlindTestRemoteAsync(RemoteCommand c)
    {
        switch (c.Kind)
        {
            case "toggle":
                await QuietlyAsync(api.SetPausedAsync(!Status.Paused));
                break;
            case "resume":
                await QuietlyAsync(api.SetPausedAsync(false));
                break;
            case "pause" or "stop":
                await QuietlyAsync(api.SetPausedAsync(true));
                break;
            case "seek" when c.Secs is double secs:
                await QuietlyAsync(api.SeekAsync(secs));
                break;
        }
        PollNow();
    }
}
