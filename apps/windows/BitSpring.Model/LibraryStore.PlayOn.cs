namespace BitSpring.Model;

// What follows a folder of the Folders section, for the queue that plays it through (PlayOn.cs;
// Android's AppCore.folderAfter). The player asks whatever section is on screen: the library is
// read at the start, its page open or not.
public sealed partial class LibraryStore
{
    /// <summary>Done once the library has been read with tracks in it (the core's first answer can come before its database is read).</summary>
    private readonly TaskCompletionSource filled = new();

    /// <summary>
    /// The folder after the one <paramref name="last"/> is in, as the section shows them (its
    /// filters, its order of tracks), worked out off the UI thread; null: none. Asked before the
    /// library has been read (the place kept at a folder's last track), it waits for it.
    /// </summary>
    private async Task<PlayOnNext?> FolderAfterAsync(string last)
    {
        await filled.Task.ConfigureAwait(false);
        await ui.Resume();
        if (FavOnly)
        {
            // (The queue kept can come back before the marks do: with the favourites alone shown,
            // none would follow.)
            await player.Marks.LoadedOnceAsync().ConfigureAwait(false);
            await ui.Resume();
        }
        var filter = new LibFilter(HiResOnly, FavOnly, "");
        var (idx, items, known, whole, sort) = (index, albumItems, marks, tree, FolderSort);
        var folders = Status?.Folders ?? [];
        PlayOnNext? next = null;
        await Background(() => next = PlayOn.After(ShownTree(filter, idx, items, known, folders, whole), last, sort, idx.Order)).ConfigureAwait(false);
        await ui.Resume();
        if (next is not null)
        {
            // (The queue is told their names and lengths first, as by Play.)
            _ = Hand(next.Paths.Select(TrackOf).OfType<TrackItem>());
        }
        return next;
    }
}
