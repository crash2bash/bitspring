namespace BitSpring.Model;

// The sleep timer (Android's SleepTimer.kt): the core has it, with the queue, so the music pauses
// with the window minimised too. Here: what the core says of it, and how long it still has.

/// <summary>The sleep timer the core has set (<see cref="Status.Sleep"/>; null there: none).</summary>
public sealed record SleepTimer
{
    /// <summary>The times offered, in minutes.</summary>
    public static readonly IReadOnlyList<int> Minutes = [10, 15, 20, 30, 45, 60, 90, 120];

    /// <summary>
    /// When the music pauses, in milliseconds on the core's own clock; null: when the track that
    /// plays ends. That clock can't be read here, but one timer has one end, from status to status.
    /// </summary>
    public long? EndsAt { get; set; }

    /// <summary>How long that is from the core's answer on, in milliseconds (0 once it is over); null as <see cref="EndsAt"/> is.</summary>
    public long? LeftMs { get; set; }

    /// <summary>
    /// Whether the timer <paramref name="was"/> ended the music since: one by the clock that is
    /// there no more (<paramref name="now"/>), or whose time is up. (One set anew is another.)
    /// </summary>
    public static bool RanOut(SleepTimer? was, SleepTimer? now) =>
        was?.EndsAt is not null && (now is null || now.LeftMs is <= 0);
}

/// <summary>
/// A timer's end on a clock of ours (<see cref="PlayerStore.Clock"/>): <paramref name="Due"/>, for
/// the timer that ends at <paramref name="EndsAt"/> on the core's. The time left is counted down
/// from it between the statuses.
/// </summary>
public readonly record struct SleepCountdown(long EndsAt, TimeSpan Due)
{
    /// <summary>
    /// The countdown of <paramref name="timer"/>, as a status that came in at <paramref name="now"/>
    /// has it; <paramref name="before"/>: the one of the status before. Null for no timer, and for
    /// the end of the track, which has no time.
    /// </summary>
    public static SleepCountdown? Of(SleepTimer? timer, TimeSpan now, SleepCountdown? before)
    {
        if (timer is not { EndsAt: long end, LeftMs: long left })
        {
            return null;
        }
        // (Each answer was a moment on its way, which puts the end that much too late: of the same
        // timer's the earliest is the nearest, and a second once shown never comes back.)
        var due = now + TimeSpan.FromMilliseconds(left);
        return new SleepCountdown(end, before is { } b && b.EndsAt == end && b.Due < due ? b.Due : due);
    }

    /// <summary>Seconds left at <paramref name="now"/>, whole ones, rounded up: 0 only once it is over.</summary>
    public long SecondsLeft(TimeSpan now) =>
        (Math.Max(0, (Due - now).Ticks) + TimeSpan.TicksPerSecond - 1) / TimeSpan.TicksPerSecond;

    /// <summary>How long from <paramref name="now"/> until another second is up (a millisecond over, so that it is); a second at most, also once it is over.</summary>
    public TimeSpan ToNextSecond(TimeSpan now)
    {
        long part = (Due - now).Ticks % TimeSpan.TicksPerSecond;
        return TimeSpan.FromTicks(part < 0 ? part + TimeSpan.TicksPerSecond : part) + TimeSpan.FromMilliseconds(1);
    }
}
