using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

// Folders played through (PlayOn.cs; Android's PlayerState.playOnWatch): the queue a folder started
// goes on into the next one as its last track starts.
public sealed partial class PlayerStore
{
    /// <summary>The path a folder ended the queue with (<c>folderPlayOnTail</c>, kept with the queue from launch to launch); null: the queue wasn't started from a folder, or was added to since.</summary>
    private string? playOnTail;
    /// <summary>The queue the next folder was last asked for; null: nothing to ask. What is found for another one comes too late.</summary>
    private QueueState? playOnAsked;
    /// <summary>Queues just replaced whose track hasn't started: they still have the old one's index, which may point at their last entry.</summary>
    private int replacing;

    /// <summary>A queue started from a folder goes on with the next folder (<c>folderPlayOn</c>, on unless switched off).</summary>
    [ObservableProperty]
    public partial bool FolderPlayOn { get; private set; }

    /// <summary>
    /// The folder that follows the one the track at a path is in, and its tracks; null: none. The
    /// library answers (<see cref="LibraryStore"/>), whatever section is on screen.
    /// </summary>
    public Func<string, Task<PlayOnNext?>>? FolderAfter { get; set; }

    /// <summary>Playing on into the next folder on or off, from now on (on at a folder's last track: at once).</summary>
    public void SetFolderPlayOn(bool on)
    {
        FolderPlayOn = on;
        settings.Put("folderPlayOn", on);
        WatchPlayOn();
    }

    private void MarkPlayOnTail(string? path)
    {
        if (path != playOnTail)
        {
            playOnTail = path;
            settings.Put("folderPlayOnTail", path ?? "");
        }
    }

    /// <summary>
    /// Looks for the next folder as a folder's last track starts (or is waited at), while
    /// <see cref="PlayOn.Goes"/> says so: added then, the core has it to open ahead, with no gap.
    /// One folder at a time. Called on every change of what it goes by.
    /// </summary>
    private void WatchPlayOn()
    {
        if (!ready)
        {
            return;
        }
        // (Not while a track starts, nor between a track and its place in the queue; nor while the
        // channel check or a blind test has the player; nor once the queue has ended: the
        // core lets the output go a little later, and the last track stays shown.)
        bool settled = replacing == 0 && !Loading && !Testing && !InBlindTest && !Status.Finished
            && PlayOn.Goes(FolderPlayOn, q.Index, q.Paths, playOnTail, Repeat, Shuffle)
            && (waiting is not null || (Status.Active && Now?.Path == q.Paths[q.Index]));
        var ask = settled ? q : null;
        if (ReferenceEquals(ask, playOnAsked))
        {
            return;
        }
        playOnAsked = ask;
        if (ask is not null)
        {
            _ = PlayOnAsync(ask);
        }
    }

    /// <summary>The next folder's tracks to the end of the queue, if it is still as it was when they were looked for.</summary>
    private async Task PlayOnAsync(QueueState asked)
    {
        if (FolderAfter is not { } after)
        {
            return;
        }
        PlayOnNext? next;
        try
        {
            next = await OnUi(after(asked.Paths[^1]));
        }
        catch (Exception)
        {
            // (None found, as far as the queue can tell: it ends here.)
            return;
        }
        if (next is not { Paths.Count: > 0 } || !ReferenceEquals(playOnAsked, asked))
        {
            return;
        }
        MarkPlayOnTail(next.Paths[^1]);
        SetQueue(q.Appending(next.Paths));
        // (Its tracks' covers lead into the Folders section; the earlier folders' to their albums,
        // as anything else in the queue does.)
        PlayedFrom = new PlayedFrom(PlayedFromKind.Folder, next.Folder);
    }
}
