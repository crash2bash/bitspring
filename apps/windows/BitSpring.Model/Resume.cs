using System.Text.Json.Serialization;

namespace BitSpring.Model;

// Where listening stopped, kept across the end of the app, a reboot and an update (ResumeStore),
// and offered back at the next start without a sound: the queue shows, Now Playing shows its
// track paused at the place, and nothing is opened in the core until Play. The Android app's
// resume (core/Resume.kt), with the same rules and the same files: the Tauri app and the Apple
// app keep the output, shuffle and repeat from launch to launch, but not the queue. The rules
// here are pure; PlayerStore applies them.

/// <summary>What the queue calls an entry its file's name doesn't say (a CUE track, a track whose tags were read).</summary>
public sealed record SavedLabel
{
    public required string Title { get; set; }
    public string? Artist { get; set; }
}

/// <summary>
/// The remembered place as it is kept (<c>resume.json</c>): the queue in play order
/// (<see cref="Paths"/>) with each entry's place in the order it was added in
/// (<see cref="Straight"/>, <see cref="NextPlace"/>: what switching shuffle off goes back to, see
/// <see cref="QueueState"/>), the entry listened to (<see cref="Index"/>), how far into it
/// (<see cref="Position"/>, seconds), how long it is (<see cref="Duration"/>, 0 when unknown),
/// and when this was saved (<see cref="SavedAt"/>, Unix ms). <see cref="Labels"/>: what the queue
/// calls its entries; <see cref="Album"/> and <see cref="Cover"/>: the current track's, when the
/// core said them (a cover only as an address: embedded art is read again from the file).
/// </summary>
public sealed record SavedPlace
{
    public IReadOnlyList<string> Paths { get; set; } = [];
    public IReadOnlyList<int> Straight { get; set; } = [];
    public int NextPlace { get; set; }
    public int Index { get; set; }
    public double Position { get; set; }
    public double Duration { get; set; }
    public long SavedAt { get; set; }
    public IReadOnlyDictionary<string, SavedLabel> Labels { get; set; } = new Dictionary<string, SavedLabel>();
    public string? Album { get; set; }
    public string? Cover { get; set; }

    [JsonIgnore]
    public QueueState Queue => new() { Paths = Paths, Index = Index, Straight = Straight, NextPlace = NextPlace };

    /// <summary>
    /// Something a start can show, or null: an index inside the queue, an added order as long as
    /// the queue (else the play order is taken for it), a position that is a number and not past
    /// the end. A file is read back as it was written, but it may come from another version.
    /// </summary>
    public SavedPlace? Checked()
    {
        if (Paths.Count == 0 || Index < 0 || Index >= Paths.Count)
        {
            return null;
        }
        bool placesFit = Straight.Count == Paths.Count && Straight.Distinct().Count() == Straight.Count && Straight.All(i => i >= 0);
        double d = double.IsFinite(Duration) && Duration > 0 ? Duration : 0;
        double p = double.IsFinite(Position) && Position > 0 ? (d > 0 ? Math.Min(Position, d) : Position) : 0;
        return this with
        {
            Straight = placesFit ? Straight : [.. Enumerable.Range(0, Paths.Count)],
            NextPlace = placesFit ? Math.Max(NextPlace, Straight.Max() + 1) : Paths.Count,
            Position = p,
            Duration = d,
        };
    }

    /// <summary>The same queue, entry and words: only the position (and the time) moved.</summary>
    public static bool SamePlace(SavedPlace a, SavedPlace b) =>
        a.Index == b.Index && a.NextPlace == b.NextPlace && a.Album == b.Album && a.Cover == b.Cover
        && a.Paths.SequenceEqual(b.Paths) && a.Straight.SequenceEqual(b.Straight)
        && a.Labels.Count == b.Labels.Count && a.Labels.All(l => b.Labels.TryGetValue(l.Key, out var other) && other == l.Value);
}

/// <summary>
/// The few numbers that change while music plays, kept apart from the <see cref="SavedPlace"/>
/// they go with (<c>resume-position.json</c>): written every ten seconds, so a long queue isn't
/// written again each time. <see cref="Of"/> is the <see cref="SavedPlace.SavedAt"/> of the place
/// they belong to; they count only for it.
/// </summary>
public sealed record SavedPosition
{
    public long Of { get; set; }
    public int Index { get; set; }
    public double Position { get; set; }
    public double Duration { get; set; }
    public long SavedAt { get; set; }
}

/// <summary>
/// The player waits to resume: the queue's entry is shown paused at <see cref="Position"/>
/// (seconds) and nothing is loaded in the core; Play starts it there. <see cref="Duration"/>: as
/// it was known when saved (0: unknown). <see cref="Album"/>, <see cref="Cover"/>: the track's.
/// </summary>
public sealed record Waiting(double Position, double Duration = 0, string? Album = null, string? Cover = null)
{
    /// <summary>Another entry of the queue waits now: from its start.</summary>
    public static readonly Waiting Start = new(0);

    /// <summary>Seeking while waiting moves the place, and no more: not past the end of a track <paramref name="length"/> long (0: unknown).</summary>
    public Waiting Seek(double seconds, double length) =>
        this with { Position = Math.Clamp(double.IsFinite(seconds) ? seconds : 0, 0, length > 0 ? length : double.MaxValue) };
}

/// <summary>Where in the queue listening is, as it is kept: entry <see cref="Index"/>, <see cref="Position"/> seconds into it.</summary>
public sealed record Spot(int Index, double Position, double Duration);

/// <summary>What is left of a remembered queue after <see cref="ResumeRules.DropGone"/>: the queue and the waiting place.</summary>
public sealed record Kept(QueueState Queue, Waiting Waiting);

/// <summary>The rules of the place kept (Resume.kt's functions).</summary>
public static class ResumeRules
{
    /// <summary>The place <paramref name="place"/> with the position kept after it, when that one belongs to it.</summary>
    public static SavedPlace WithPosition(SavedPlace place, SavedPosition? pos) =>
        pos is not null && pos.Of == place.SavedAt && pos.Index == place.Index && pos.SavedAt >= place.SavedAt
            ? place with { Position = pos.Position, Duration = pos.Duration > 0 ? pos.Duration : place.Duration, SavedAt = pos.SavedAt }
            : place;

    /// <summary>
    /// The place to keep, from the player's state: null when there is nothing to resume (the
    /// queue is empty). <paramref name="waiting"/>: the player waits to resume (its place stays
    /// the place). <paramref name="loaded"/>: the core has a track of the queue loaded
    /// (<paramref name="position"/> and <paramref name="duration"/> are its, the index the
    /// queue's). <paramref name="ended"/>: the queue played to its end: its first track from the
    /// start, not "nothing". Anything else (stopped, a track that didn't start, the playing entry
    /// taken out of the queue) keeps the entry Play would start, from its start.
    /// </summary>
    public static Spot? SpotToKeep(QueueState q, Waiting? waiting, bool loaded, bool ended, double position, double duration)
    {
        if (q.Paths.Count == 0)
        {
            return null;
        }
        int? i = q.Index >= 0 && q.Index < q.Paths.Count ? q.Index : null;
        static double Positive(double v) => double.IsFinite(v) && v > 0 ? v : 0;
        if (waiting is not null && i is int w)
        {
            return new Spot(w, waiting.Position, waiting.Duration);
        }
        if (ended)
        {
            return new Spot(0, 0, 0);
        }
        if (loaded && i is int at)
        {
            return new Spot(at, Positive(position), Positive(duration));
        }
        return new Spot(i ?? 0, 0, 0);
    }

    /// <summary>
    /// The remembered queue <paramref name="q"/> without the entries <paramref name="keep"/> says
    /// are gone, quietly. The waiting entry still there stays it, at its place; gone, the next one
    /// still there takes its place from its start (past the end, the queue's first one left).
    /// Null when nothing is left to resume.
    /// </summary>
    public static Kept? DropGone(QueueState q, Waiting waiting, Func<string, bool> keep)
    {
        var left = Enumerable.Range(0, q.Paths.Count).Where(i => keep(q.Paths[i])).ToList();
        if (left.Count == 0)
        {
            return null;
        }
        if (left.Count == q.Paths.Count)
        {
            return new Kept(q, waiting);
        }
        var queue = q with
        {
            Paths = [.. left.Select(i => q.Paths[i])],
            Straight = [.. left.Select(i => i < q.Straight.Count ? q.Straight[i] : i)],
        };
        int same = left.IndexOf(q.Index);
        if (same >= 0)
        {
            return new Kept(queue with { Index = same }, waiting);
        }
        int after = left.FindIndex(i => i > q.Index);
        return new Kept(queue with { Index = after >= 0 ? after : 0 }, Waiting.Start);
    }
}
