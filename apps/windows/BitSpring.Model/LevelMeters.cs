namespace BitSpring.Model;

/// <summary>
/// The L/R meters as a display drives them: <see cref="Frame"/> once per display frame (WinUI's
/// <c>CompositionTarget.Rendering</c>), on the UI thread, then draw <see cref="Ballistics"/>.
/// The core is asked for the peaks every 40 ms at most, off the UI thread, and a frame never
/// waits for its answer: it moves on with the last peaks heard. Nothing here raises property
/// changes, so the meters cost no bindings, however many frames the display has.
/// </summary>
public sealed class LevelMeters(PlayerApi api)
{
    private static readonly double[] Silence = [];

    private volatile double[] peaks = Silence;
    private int asking;
    private long askedAt;
    private bool asked;
    private long frameAt = long.MinValue;

    public MeterBallistics Ballistics { get; } = new();

    /// <summary>
    /// One display frame at <paramref name="nowMs"/> (a steady clock in milliseconds), with music
    /// <paramref name="playing"/> or not (<see cref="PlayerStore.Playing"/>). Answers whether more
    /// frames are needed: while music plays, and until the meters have fallen back after it stops.
    /// </summary>
    public bool Frame(long nowMs, bool playing)
    {
        if (!playing)
        {
            peaks = Silence;
        }
        else if ((!asked || nowMs - askedAt >= MeterBallistics.FrameMs) && Interlocked.CompareExchange(ref asking, 1, 0) == 0)
        {
            // The core keeps the loudest peak since it was last asked: after a pause in asking,
            // that one is old news, and the answer is dropped (the next one counts).
            bool fresh = asked && nowMs - askedAt <= 4 * MeterBallistics.FrameMs;
            asked = true;
            askedAt = nowMs;
            _ = Ask(fresh);
        }
        double elapsed = frameAt == long.MinValue ? MeterBallistics.FrameMs : nowMs - frameAt;
        frameAt = nowMs;
        Ballistics.Advance(playing ? peaks : Silence, nowMs, elapsed);
        return playing || !Ballistics.AtRest;
    }

    private async Task Ask(bool keep)
    {
        try
        {
            var heard = await api.MeterAsync().ConfigureAwait(false);
            if (keep)
            {
                peaks = [.. heard];
            }
        }
        catch (Exception)
        {
            // No level this time: the meters fall as in silence until the next answer.
            peaks = Silence;
        }
        finally
        {
            Volatile.Write(ref asking, 0);
        }
    }
}
