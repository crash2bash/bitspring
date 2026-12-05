using System.Globalization;

namespace BitSpring.Model;

/// <summary>
/// The level meters' ballistics, as Display.svelte (and the Apple app's MeterBallistics.swift)
/// have them: instant attack, a release of 0.8 dB per 40 ms frame (about 20 dB/s), and a peak
/// mark that holds for 1.5 s, then sinks at about 10 dB/s until the level meets it. 30 segments
/// from −60 dB. Pure: the display drives it once per frame and draws what it says, so the meters
/// move at the display's rate without a property change per frame.
/// </summary>
public sealed class MeterBallistics
{
    public const double Floor = -60;
    public const int Segments = 30;
    /// <summary>How often the meters ask the core for the level (ms): the web UI's frame.</summary>
    public const int FrameMs = 40;

    private readonly double[] level = [Floor, Floor];
    private readonly double[] hold = [Floor, Floor];
    private readonly long[] holdAt = [0, 0];

    /// <summary>The level per channel (dB, <see cref="Floor"/> at rest).</summary>
    public IReadOnlyList<double> Level => level;

    /// <summary>The held peak per channel (dB).</summary>
    public IReadOnlyList<double> Hold => hold;

    /// <summary>Top edge (dB) of segment <paramref name="i"/>.</summary>
    public static double SegmentDb(int i) => Floor + (i + 1) * -Floor / Segments;

    /// <summary>One 40 ms frame: <paramref name="peaks"/> (dBFS per channel, empty for silence) at <paramref name="nowMs"/>.</summary>
    public void Step(IReadOnlyList<double> peaks, long nowMs) => Move(peaks, nowMs, 1);

    /// <summary>
    /// Moved on to <paramref name="nowMs"/> with the last <paramref name="peaks"/> heard, the
    /// release and the sinking hold scaled to the time since the last call (<see cref="Step"/>'s
    /// rates per 40 ms), so a display can draw every one of its frames with the same ballistics.
    /// </summary>
    public void Advance(IReadOnlyList<double> peaks, long nowMs, double elapsedMs) =>
        Move(peaks, nowMs, Math.Clamp(elapsedMs, 0, 200) / FrameMs);

    private void Move(IReadOnlyList<double> peaks, long nowMs, double frames)
    {
        for (int c = 0; c < 2; c++)
        {
            level[c] = Math.Max(Math.Max(c < peaks.Count ? peaks[c] : Floor, level[c] - 0.8 * frames), Floor);
            if (level[c] >= hold[c])
            {
                hold[c] = level[c];
                holdAt[c] = nowMs;
            }
            else if (nowMs - holdAt[c] > 1500)
            {
                hold[c] = Math.Max(level[c], hold[c] - 0.4 * frames);
            }
        }
    }

    /// <summary>Both meters are down: nothing more to draw until music plays again.</summary>
    public bool AtRest => level.All(v => v <= Floor) && hold.All(v => v <= Floor);

    /// <summary>Whether segment <paramref name="i"/> of channel <paramref name="c"/> is lit: under the level, or the held peak's.</summary>
    public bool IsLit(int c, int i) => level[c] >= SegmentDb(i) - 0.01 || i == HoldSegment(c);

    /// <summary>The one segment the held peak falls in, or −1.</summary>
    public int HoldSegment(int c)
    {
        if (hold[c] <= Floor + 1)
        {
            return -1;
        }
        int segment = (int)Math.Ceiling((hold[c] - Floor) * Segments / -Floor) - 1;
        return Math.Clamp(segment, 0, Segments - 1);
    }

    /// <summary>
    /// The level as whole decibels, as the figure beside the meter shows it ("−15", "−∞"):
    /// rounded as JavaScript's Math.round does (halves up), with a true minus sign.
    /// </summary>
    public string Figure(int c) =>
        level[c] <= Floor ? "−∞" : ((int)Math.Floor(level[c] + 0.5)).ToString(CultureInfo.InvariantCulture).Replace('-', '−');

    /// <summary>The zone segment <paramref name="i"/> is drawn in: hot within 1 dB of full scale, warm above −12 dB.</summary>
    public static MeterZone ZoneOf(int i) => SegmentDb(i) switch
    {
        > -1 => MeterZone.Hot,
        > -12 => MeterZone.Warm,
        _ => MeterZone.Cool,
    };
}

/// <summary>The colour a meter segment is drawn in.</summary>
public enum MeterZone
{
    Cool,
    Warm,
    Hot,
}
