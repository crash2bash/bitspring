using System.Diagnostics;
using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

/// <summary>
/// The blind test while it is open (AbxDialog.svelte with the page's part of it, +page.svelte's
/// <c>interrupted</c> and <c>endAbx</c>; the Apple app's AbxStore): it notes what the player was
/// playing, prepares the two on the output picked, follows the position (and starts the music
/// over when it has run out), and when it is closed stops its sound and plays the queue's track
/// on from where it was, paused if it was.
/// </summary>
/// <remarks>
/// Used on the UI thread. Only <see cref="CloseAsync"/> ends a test, and whatever way leads
/// there gives the player back. Answers for a test already closed are dropped.
/// </remarks>
public sealed partial class AbxStore(PlayerApi api, PlayerStore player, IUiDispatcher ui) : ObservableObject
{
    /// <summary>How often the position is read while a test is open (the web's timer).</summary>
    public static readonly TimeSpan Follow = TimeSpan.FromMilliseconds(200);

    private Interrupted? interrupted;

    /// <summary>The sleep timer there was as the test began.</summary>
    private SleepTimer? sleep;
    private int generation;
    private CancellationTokenSource? timer;
    private Task? starting;
    private long positionAt = Stopwatch.GetTimestamp();

    /// <summary>The position is read every <see cref="Follow"/> (tests turn it off and step by hand).</summary>
    public bool Polling { get; init; } = true;

    /// <summary>The test open; null: none.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(IsOpen))]
    public partial AbxRequest? Request { get; private set; }

    public bool IsOpen => Request is not null;

    [ObservableProperty]
    public partial AbxView View { get; private set; } = new();

    /// <summary>The position in the music as last read (it runs on between reads: <see cref="PositionNow"/>).</summary>
    [ObservableProperty]
    public partial double Position { get; private set; }

    /// <summary>How long the compared music is.</summary>
    [ObservableProperty]
    public partial double Duration { get; private set; }

    /// <summary>The notes on what was done to make the two comparable (empty until they are prepared).</summary>
    public IReadOnlyList<AbxNote> Notes => Request is { } r && View.Prepared is { } p ? Abx.Notes(r.Kind, p) : [];

    partial void OnViewChanged(AbxView value) => OnPropertyChanged(nameof(Notes));

    /// <summary>The position now, for the bar: run on from the last read while the music plays.</summary>
    public double PositionNow()
    {
        if (View.Paused || !View.Ready)
        {
            return Position;
        }
        return Math.Min(Duration, Position + Stopwatch.GetElapsedTime(positionAt).TotalSeconds);
    }

    /// <summary>Opens a test: what plays now is noted, the two are prepared (seconds), then A plays.</summary>
    public Task StartAsync(AbxRequest next)
    {
        if (Request is not null)
        {
            return Task.CompletedTask;
        }
        interrupted = player.Interruption();
        sleep = player.Status.Sleep;
        int mine = ++generation;
        View = new AbxView();
        Position = Duration = 0;
        Request = next;
        player.HandOver(true);
        var start = PrepareAsync(next, mine);
        starting = start.IsCompleted ? null : start;
        if (Polling)
        {
            timer = new CancellationTokenSource();
            _ = FollowAsync(mine, timer.Token);
        }
        return start;
    }

    private async Task PrepareAsync(AbxRequest next, int mine)
    {
        try
        {
            var info = await api.AbxStartAsync(next.Kind, next.A, next.Kind == AbxKind.Files ? next.B : null, player.Selected, player.Exclusive, View.Total, player.PlayGeneration)
                .ConfigureAwait(false);
            await ui.Resume();
            if (mine == generation)
            {
                View = View.PreparedWith(info);
                Duration = info.Prepared.Seconds;
                positionAt = Stopwatch.GetTimestamp();
                starting = null;
            }
        }
        catch (Exception e)
        {
            await ui.Resume();
            if (mine == generation)
            {
                View = View.Failed(PlayerApi.EngineErrorOf(e));
                starting = null;
            }
        }
    }

    private async Task FollowAsync(int mine, CancellationToken stop)
    {
        while (!stop.IsCancellationRequested && mine == generation)
        {
            try
            {
                await Task.Delay(Follow, stop).ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                return;
            }
            await ui.Resume();
            await StepAsync(mine);
        }
    }

    /// <summary>One read of the position (the timer's step; tests call it by hand).</summary>
    public Task StepAsync() => StepAsync(generation);

    private async Task StepAsync(int mine)
    {
        if (!View.Ready || mine != generation || Request is null)
        {
            return;
        }
        Status s;
        try
        {
            s = await api.StatusAsync().ConfigureAwait(false);
        }
        catch (Exception)
        {
            return;
        }
        await ui.Resume();
        if (mine != generation || Request is null)
        {
            return;
        }
        if (s.Active && !s.Finished)
        {
            Position = s.Position;
            positionAt = Stopwatch.GetTimestamp();
            if (View.Paused != s.Paused)
            {
                View = View with { Paused = s.Paused };
            }
        }
        else if (!View.Busy && !View.Paused)
        {
            // The music ran out: the side listened to starts over.
            try
            {
                await api.AbxListenAsync(View.Listening).ConfigureAwait(false);
            }
            catch (Exception)
            {
            }
            await ui.Resume();
        }
    }

    /// <summary>Listen to A, B or X (keys A, B, X): from where the music is.</summary>
    public async Task ListenAsync(AbxWhich which)
    {
        if (View.Listen(which) is not { } next)
        {
            return;
        }
        View = next;
        int mine = generation;
        try
        {
            await api.AbxListenAsync(which).ConfigureAwait(false);
            await ui.Resume();
            if (mine == generation)
            {
                View = View.Listened();
            }
        }
        catch (Exception e)
        {
            await ui.Resume();
            if (mine == generation)
            {
                View = View.Failed(PlayerApi.EngineErrorOf(e));
            }
        }
    }

    /// <summary>"X is A" (key 1) or "X is B" (key 2): the next trial gets an X of its own; the score comes with the last.</summary>
    public async Task AnswerAsync(bool isA)
    {
        if (View.Answer() is not { } next)
        {
            return;
        }
        View = next;
        int mine = generation;
        try
        {
            var p = await api.AbxAnswerAsync(isA).ConfigureAwait(false);
            await ui.Resume();
            if (mine == generation)
            {
                View = View.Answered(p);
            }
        }
        catch (Exception e)
        {
            await ui.Resume();
            if (mine == generation)
            {
                View = View.Failed(PlayerApi.EngineErrorOf(e));
            }
        }
    }

    /// <summary>"Test again": the same two, from the first trial.</summary>
    public async Task AgainAsync()
    {
        if (View.Result is null)
        {
            return;
        }
        View = View.Again();
        try
        {
            await api.AbxAgainAsync().ConfigureAwait(false);
        }
        catch (Exception)
        {
        }
        await ui.Resume();
    }

    /// <summary>How many trials: only before the first answer.</summary>
    public async Task SetTrialsAsync(int n)
    {
        if (!View.ChoosesTrials || !View.Ready)
        {
            return;
        }
        int mine = generation;
        int total;
        try
        {
            total = await api.AbxSetTrialsAsync(n).ConfigureAwait(false);
        }
        catch (Exception)
        {
            await ui.Resume();
            return;
        }
        await ui.Resume();
        if (mine == generation && View.ChoosesTrials)
        {
            View = View with { Total = total };
        }
    }

    /// <summary>The test's sound paused or on (Space): kept by the test, so the music isn't started over.</summary>
    public async Task TogglePauseAsync()
    {
        if (!View.Ready || Request is null)
        {
            return;
        }
        bool paused = !View.Paused;
        if (paused)
        {
            Position = PositionNow();
        }
        positionAt = Stopwatch.GetTimestamp();
        View = View with { Paused = paused };
        try
        {
            await api.SetPausedAsync(paused).ConfigureAwait(false);
        }
        catch (Exception)
        {
        }
        await ui.Resume();
    }

    public async Task SeekAsync(double seconds)
    {
        if (!View.Ready)
        {
            return;
        }
        Position = Math.Clamp(seconds, 0, Duration);
        positionAt = Stopwatch.GetTimestamp();
        try
        {
            await api.SeekAsync(Position).ConfigureAwait(false);
        }
        catch (Exception)
        {
        }
        await ui.Resume();
    }

    /// <summary>
    /// Ends the test, whichever way it is left: its sound stops, the player is given back, and
    /// (<paramref name="resume"/>) what it interrupted plays on from where it was, paused if it
    /// was. Closed before the test had taken the output, the music never stopped and is left alone.
    /// </summary>
    public async Task CloseAsync(bool resume = true)
    {
        if (Request is null)
        {
            return;
        }
        var (was, slept) = (interrupted, sleep);
        interrupted = null;
        Request = null;
        generation++;
        timer?.Cancel();
        timer = null;
        var pending = starting;
        starting = null;
        try
        {
            await api.AbxStopAsync().ConfigureAwait(false);
        }
        catch (Exception)
        {
        }
        // A start still being prepared: stopped again once it has answered, so it can't take the
        // output after the stop overtook it.
        if (pending is not null)
        {
            try
            {
                await pending.ConfigureAwait(false);
                await api.AbxStopAsync().ConfigureAwait(false);
            }
            catch (Exception)
            {
            }
        }
        await ui.Resume();
        player.HandOver(false);
        bool outputGone = await player.LookAtOutputsMissedAsync();
        bool active = false, asleep = false;
        try
        {
            var s = await api.StatusAsync().ConfigureAwait(false);
            (active, asleep) = (s.Active, SleepTimer.RanOut(slept, s.Sleep));
        }
        catch (Exception)
        {
        }
        await ui.Resume();
        if (resume && was is not null && Abx.ResumeAfter(was, player.Queue, active))
        {
            // (Its output went during the test: not out loud on another one. Nor after the sleep
            // timer's time, which came during it.)
            await player.ResumeAsync(outputGone || asleep ? was with { Paused = true } : was);
        }
    }
}
