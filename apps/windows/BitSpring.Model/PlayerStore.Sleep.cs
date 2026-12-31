using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

// The sleep timer (Android's PlayerState.sleep, SleepTimer.kt): set in the core, which pauses the
// music and takes it off by itself; the player shows it, and counts down between the statuses.
public sealed partial class PlayerStore
{
    private SleepCountdown? sleepEnd;
    private CancellationTokenSource? sleepTicks;

    /// <summary>
    /// The clock the sleep timer is counted down by (the system's unless a test gives its own):
    /// Windows' performance counter, which goes on while the computer sleeps, as the core's does.
    /// </summary>
    public TimeProvider Clock { get; init; } = TimeProvider.System;

    private TimeSpan ClockNow => Clock.GetElapsedTime(0);

    /// <summary>A sleep timer is set.</summary>
    [ObservableProperty]
    public partial bool SleepOn { get; private set; }

    /// <summary>The time left on it: "24:10"; "" with none, and for the end of the track.</summary>
    [ObservableProperty]
    public partial string SleepTime { get; private set; } = "";

    /// <summary>The timer in a sentence: "The music pauses in 24:10"; with none, what one does.</summary>
    [ObservableProperty]
    public partial string SleepLine { get; private set; } = "";

    /// <summary>There is a track whose end the timer can wait for (none once the queue has played out, though its last one is still shown).</summary>
    [ObservableProperty]
    public partial bool CanSleepAfterTrack { get; private set; }

    /// <summary>The music pauses <paramref name="minutes"/> from now.</summary>
    public Task SleepInAsync(int minutes) => SetSleepAsync(api.SetSleepTimerAsync(minutes: minutes));

    /// <summary>The music pauses when the track that plays ends; the one after it waits, paused.</summary>
    public Task SleepAfterTrackAsync() => SetSleepAsync(api.SetSleepTimerAsync(endOfTrack: true));

    public Task SleepOffAsync() => SetSleepAsync(api.SetSleepTimerAsync());

    private async Task SetSleepAsync(Task set)
    {
        await QuietlyAsync(set);
        PollNow();
    }

    /// <summary>A status came in: the countdown goes by it from now on.</summary>
    private void FollowSleep()
    {
        sleepEnd = SleepCountdown.Of(Status.Sleep, ClockNow, sleepEnd);
        CountSleep();
    }

    /// <summary>The time left is shown anew each second, only while there is any and the window can be seen.</summary>
    private void CountSleep()
    {
        bool count = visible && sleepEnd is not null;
        if (count == (sleepTicks is not null))
        {
            return;
        }
        sleepTicks?.Cancel();
        sleepTicks = null;
        if (count)
        {
            sleepTicks = new CancellationTokenSource();
            _ = CountSleepAsync(sleepTicks.Token);
        }
    }

    private async Task CountSleepAsync(CancellationToken token)
    {
        while (sleepEnd is { } end)
        {
            try
            {
                await Task.Delay(end.ToNextSecond(ClockNow), token).ConfigureAwait(false);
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
            ShowSleep();
        }
    }

    /// <summary>The timer in words. (Each second only these change: nothing else on the screen is touched.)</summary>
    private void ShowSleep()
    {
        var s = Strings;
        SleepOn = Status.Sleep is not null;
        SleepTime = sleepEnd is { } end ? Format.Clock(end.SecondsLeft(ClockNow)) : "";
        SleepLine = !SleepOn ? s.T("sleep.helpComputer")
            : sleepEnd is null ? s.T("sleep.leftTrack")
            : s.T("sleep.left", ("time", SleepTime));
    }
}
