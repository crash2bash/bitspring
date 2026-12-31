using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

// The album page's rip check (Library.svelte's checkRip, the Apple app's AlbumChecks): a CD rip
// against other people's rips of the same disc in the CUETools database. An answer from before
// shows as the album opens; "Verify the rip" asks first (the page does: nothing else in the
// library goes online), then the core reads the whole album and asks the database once.
public sealed partial class LibraryStore
{
    /// <summary>How often a check that runs is asked how far it has read (Library.svelte's).</summary>
    public static readonly TimeSpan RipProgressEvery = TimeSpan.FromMilliseconds(400);

    /// <summary>What the checks came to, by album, for as long as the app runs, with the files each was of: the album changed since, its answer counts no more.</summary>
    private readonly Dictionary<string, (IReadOnlyList<string> Paths, RipResult Result)> rips = [];
    private Task ripLoad = Task.CompletedTask;
    private (string Album, int Done, int Total)? ripping;
    /// <summary>Why the last check failed (offline, the database out of reach), and of which album.</summary>
    private (string Album, EngineError Error)? ripFailed;

    /// <summary>"Reading track 2 of 12…" while the album open is checked; null otherwise.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(RipLabel))]
    public partial string? RipProgress { get; private set; }

    /// <summary>The key's words: "Verify the rip", or how far the check is.</summary>
    public string RipLabel => RipProgress ?? Strings.T("rip.check");

    /// <summary>"Rip: verified. The audio is the same as in 7 other rips of this disc."; "" with no answer.</summary>
    [ObservableProperty]
    public partial string RipLine { get; private set; } = "";

    /// <summary>The answer says something is wrong with the rip.</summary>
    [ObservableProperty]
    public partial bool RipWarns { get; private set; }

    /// <summary>"Couldn't verify the rip: ..." for the album open.</summary>
    [ObservableProperty]
    public partial string? RipError { get; private set; }

    /// <summary>The key shows: an album a CD could hold, not answered for yet (or not in the database so far), or being read now.</summary>
    [ObservableProperty]
    public partial bool CanCheckRip { get; private set; }

    /// <summary>A check is running (for any album): the key waits.</summary>
    [ObservableProperty]
    public partial bool CheckingRip { get; private set; }

    /// <summary>The earlier answer of the album open has been asked for (tests wait on it).</summary>
    public Task RipLoadedAsync() => ripLoad;

    /// <summary>What is known of the rip of <paramref name="album"/>, its files being <paramref name="paths"/>.</summary>
    private RipResult? RipOf(string album, IReadOnlyList<string> paths) =>
        rips.TryGetValue(album, out var known) && known.Paths.SequenceEqual(paths) ? known.Result : null;

    /// <summary>The album page opened: an earlier answer asked for, the words and badges set.</summary>
    private void RipOnOpen()
    {
        if (OpenAlbum is { } open && Quality.RipFit([.. AlbumTracks.Select(t => t.Track)]))
        {
            List<string> paths = [.. AlbumTracks.Select(t => t.Path)];
            if (ripping?.Album != open.Id)
            {
                ripLoad = LoadCachedRipAsync(open.Id, paths);
            }
        }
        RipWords();
    }

    private async Task LoadCachedRipAsync(string album, List<string> paths)
    {
        // (Asked each time: only the core sees that the files under these names are others now.)
        var before = RipOf(album, paths);
        RipResult? found;
        try
        {
            found = await OnUi(api.RipCachedAsync(paths));
        }
        catch (Exception)
        {
            return;
        }
        // (A check finished meanwhile knows better.)
        if (!ReferenceEquals(RipOf(album, paths), before) || ripping?.Album == album)
        {
            return;
        }
        if (found is not null)
        {
            rips[album] = (paths, found);
        }
        else if (!rips.Remove(album))
        {
            return;
        }
        RipWords();
    }

    /// <summary>
    /// The album open read and compared with the database's rips, after the listener's yes. One
    /// check at a time; it goes on when another album is opened meanwhile.
    /// </summary>
    public async Task CheckRipAsync()
    {
        if (OpenAlbum is not { } open || ripping is not null || !Quality.RipFit([.. AlbumTracks.Select(t => t.Track)]))
        {
            return;
        }
        List<string> paths = [.. AlbumTracks.Select(t => t.Path)];
        ripping = (open.Id, 0, paths.Count);
        ripFailed = null;
        CheckingRip = true;
        RipWords();
        using var done = new CancellationTokenSource();
        _ = FollowRipAsync(done.Token);
        try
        {
            rips[open.Id] = (paths, await OnUi(api.RipCheckAsync(paths)));
        }
        catch (Exception e)
        {
            ripFailed = (open.Id, PlayerApi.EngineErrorOf(e));
        }
        finally
        {
            done.Cancel();
            ripping = null;
            CheckingRip = false;
            RipWords();
        }
    }

    /// <summary>How far the check has read, asked until it is <paramref name="done"/>.</summary>
    private async Task FollowRipAsync(CancellationToken done)
    {
        while (!done.IsCancellationRequested)
        {
            (int Done, int Total)? read = null;
            try
            {
                await Task.Delay(RipProgressEvery, done).ConfigureAwait(false);
                read = await api.RipProgressAsync().ConfigureAwait(false);
            }
            catch (OperationCanceledException)
            {
                return;
            }
            catch (Exception)
            {
                // Asked again at the next turn.
            }
            await ui.Resume();
            // (None is reading: the database is being asked. The last count stays.)
            if (!done.IsCancellationRequested && read is var (tracks, total) && ripping is { } now)
            {
                ripping = now with { Done = tracks, Total = total };
                RipWords();
            }
        }
    }

    /// <summary>The album page's words about the rip and the rows' badges, from what is known.</summary>
    private void RipWords()
    {
        var s = Strings;
        if (OpenAlbum is not { } open)
        {
            RipProgress = RipError = null;
            RipLine = "";
            RipWarns = CanCheckRip = false;
            return;
        }
        var rip = RipOf(open.Id, [.. AlbumTracks.Select(t => t.Path)]);
        for (int i = 0; i < AlbumTracks.Count; i++)
        {
            AlbumTracks[i].RipDiffers = Quality.RipMiss(rip, i);
        }
        var reading = ripping?.Album == open.Id ? ripping : null;
        RipProgress = reading is { } r ? s.T("rip.reading", ("done", s.Num(r.Done)), ("total", s.Num(r.Total))) : null;
        RipLine = rip is not null && reading is null ? $"{s.T("rip.label")}: {s.RipText(rip, [.. AlbumTracks.Select(t => t.Track.TrackNumber)])}" : "";
        RipWarns = Quality.RipBad(rip);
        RipError = ripFailed is { } failed && failed.Album == open.Id ? s.T("rip.error", ("error", s.ErrorText(failed.Error))) : null;
        CanCheckRip = reading is not null || Quality.RipOffer(Quality.RipFit([.. AlbumTracks.Select(t => t.Track)]), rip);
    }
}
