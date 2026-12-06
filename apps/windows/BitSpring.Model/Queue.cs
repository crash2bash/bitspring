namespace BitSpring.Model;

/// <summary>
/// The play queue as the web UI keeps it (+page.svelte's <c>queue</c>, <c>index</c>,
/// <c>straight</c>, <c>nextPlace</c>; the Apple app's QueueState): the paths in the order they
/// play, the entry playing (−1: none), and each entry's place in the order the tracks were added
/// in, which shuffle comes back to. A value: each change is a new state, which the player shows
/// and mirrors to the core.
/// </summary>
public sealed record QueueState
{
    public static readonly QueueState Empty = new();

    public IReadOnlyList<string> Paths { get; init; } = [];
    public int Index { get; init; } = -1;
    public IReadOnlyList<int> Straight { get; init; } = [];
    public int NextPlace { get; init; }

    /// <summary>Added to the end of the queue (of a shuffled one too: what was just added plays last).</summary>
    public QueueState Appending(IReadOnlyList<string> more) => this with
    {
        Paths = [.. Paths, .. more],
        Straight = [.. Straight, .. Enumerable.Range(NextPlace, more.Count)],
        NextPlace = NextPlace + more.Count,
    };

    /// <summary>The queue is <paramref name="list"/> now, in this order (the entry playing is left as it was).</summary>
    public QueueState Replacing(IReadOnlyList<string> list) => this with
    {
        Paths = [.. list],
        Straight = [.. Enumerable.Range(0, list.Count)],
        NextPlace = list.Count,
    };

    /// <summary>The queue in <paramref name="order"/> (indices into the present one); the playing track stays the playing track.</summary>
    public QueueState Reordered(IReadOnlyList<int> order) => this with
    {
        Paths = [.. order.Select(i => Paths[i])],
        Straight = [.. order.Select(i => Straight[i])],
        Index = Index >= 0 ? IndexOf(order, Index) : -1,
    };

    /// <summary>
    /// Entry <paramref name="i"/> taken out. <c>Current</c>: it was the one playing, which then
    /// stops (the queue plays nothing: index −1).
    /// </summary>
    public (QueueState Queue, bool Current) Removing(int i)
    {
        var rest = this with
        {
            Paths = [.. Paths.Take(i), .. Paths.Skip(i + 1)],
            Straight = [.. Straight.Take(i), .. Straight.Skip(i + 1)],
        };
        if (i < Index)
        {
            return (rest with { Index = Index - 1 }, false);
        }
        return i == Index ? (rest with { Index = -1 }, true) : (rest, false);
    }

    /// <summary>
    /// The entries at <paramref name="from"/> moved to before <paramref name="to"/> (a drag in
    /// the queue's list); the playing track stays the playing track.
    /// </summary>
    public QueueState Moving(IReadOnlyCollection<int> from, int to)
    {
        var moved = from.Where(i => i >= 0 && i < Paths.Count).Distinct().Order().ToList();
        var order = Enumerable.Range(0, Paths.Count).Where(i => !moved.Contains(i)).ToList();
        int at = to - moved.Count(i => i < to);
        order.InsertRange(Math.Clamp(at, 0, order.Count), moved);
        return Reordered(order);
    }

    public bool Equals(QueueState? other) =>
        other is not null && Index == other.Index && NextPlace == other.NextPlace
        && Paths.SequenceEqual(other.Paths) && Straight.SequenceEqual(other.Straight);

    public override int GetHashCode() => HashCode.Combine(Index, NextPlace, Paths.Count);

    private static int IndexOf(IReadOnlyList<int> order, int value)
    {
        for (int i = 0; i < order.Count; i++)
        {
            if (order[i] == value)
            {
                return i;
            }
        }
        return -1;
    }
}

/// <summary>
/// The order a shuffled queue plays in, and the way back to the order it was added in
/// (apps/desktop/src/lib/playOrder.ts). Shuffling reorders the queue itself, once: what the queue
/// shows is what plays, and the track after the current one is known ahead (the core opens it
/// early to join it on without a gap). Each entry remembers its place in the straight order, so
/// switching shuffle off puts the queue back, also after tracks were added or removed.
/// </summary>
public static class PlayOrder
{
    /// <summary>The repeat mode the key switches to next: off → all → one → off, as the desktop's key.</summary>
    public static RepeatMode NextRepeat(RepeatMode mode) => mode switch
    {
        RepeatMode.Off => RepeatMode.All,
        RepeatMode.All => RepeatMode.One,
        _ => RepeatMode.Off,
    };

    /// <summary>
    /// A random order for <paramref name="length"/> entries, as indices into the present order.
    /// Entry <paramref name="first"/> (the one playing, or the one asked for) leads it; −1
    /// shuffles them all.
    /// </summary>
    public static int[] Shuffled(int length, int first, Random random)
    {
        int[] rest = [.. Enumerable.Range(0, length).Where(i => i != first)];
        // Fisher–Yates: every order is equally likely.
        random.Shuffle(rest);
        return first >= 0 && first < length ? [first, .. rest] : rest;
    }

    /// <summary>The order that puts entries back by their <paramref name="places"/> in the straight order (indices into the present order).</summary>
    public static int[] Straight(IReadOnlyList<int> places) =>
        [.. Enumerable.Range(0, places.Count).OrderBy(i => places[i])];
}
