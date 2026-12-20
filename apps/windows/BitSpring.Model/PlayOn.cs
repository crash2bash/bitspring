namespace BitSpring.Model;

// Folders played through (Android's PlayOn.kt): a queue started in the Folders section goes on, as
// its last track starts, with the next folder in the tree (the next album beside it, say), one
// folder at a time, instead of stopping. The queue stays a folder long, and the next folder is
// there before the last track ends: the core opens it ahead, with no gap between them.

/// <summary>The next folder's tracks to add after the queue's last one, and the folder they are in.</summary>
public sealed record PlayOnNext(string Folder, IReadOnlyList<string> Paths);

/// <summary>The rules of playing folders through: plain functions, for the stores and the tests.</summary>
public static class PlayOn
{
    /// <summary>
    /// Whether the queue goes on into the next folder now: switched <paramref name="on"/>, the
    /// queue's last entry playing (or waited at), and that entry still the last one a folder put
    /// there (<paramref name="tail"/>: a queue added to or changed since ends with something else).
    /// Not with repeat (the queue comes round again, or the track does) nor shuffle (a random order
    /// has no next folder).
    /// </summary>
    public static bool Goes(bool on, int index, IReadOnlyList<string> paths, string? tail, RepeatMode repeat, bool shuffle) =>
        on && tail is not null && repeat == RepeatMode.Off && !shuffle && paths.Count > 0 && index == paths.Count - 1 && paths[^1] == tail;

    /// <summary>
    /// What follows the track at <paramref name="last"/> in <paramref name="tree"/>: the next folder
    /// with files of its own after the one its file is in, those files in <paramref name="sort"/>'s
    /// order (as "Play" plays them). Null when it is not in the tree any more or nothing follows.
    /// </summary>
    public static PlayOnNext? After(FolderTree tree, string last, FolderSort sort, TextOrder order) =>
        tree.FolderOf(last) is { } here && tree.After(here) is { } next
            ? new PlayOnNext(next.Path, [.. FolderSorts.SortFolderTracks(next.Tracks, sort, order).Select(t => t.Path)])
            : null;
}
