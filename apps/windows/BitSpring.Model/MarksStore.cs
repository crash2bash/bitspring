using System.Text.RegularExpressions;

namespace BitSpring.Model;

/// <summary>
/// What the listener marked: favourite tracks (marks.svelte.ts, the Apple app's MarksStore). Kept
/// by the core (on this machine only); a change made here shows at once and is then confirmed by
/// it. On the UI thread, as the stores that read it; <see cref="Changed"/> says when to read
/// again.
/// </summary>
public sealed partial class MarksStore(PlayerApi api, IUiDispatcher ui)
{
    private Dictionary<string, Mark> tracks = [];
    private Dictionary<string, AlbumMark> albums = [];
    /// <summary>The core's revision shown (see <see cref="Marks.Rev"/>); −1: nothing fetched yet.</summary>
    private long rev = -1;

    /// <summary>The marks shown changed (fetched, or a change made here).</summary>
    public event Action? Changed;

    public bool IsFavorite(string path) => tracks.TryGetValue(path, out var mark) && mark.Fav;

    /// <summary>The stars on <paramref name="path"/>, 0 to 5.</summary>
    public int RatingOf(string path) => tracks.TryGetValue(path, out var mark) ? mark.Rating : 0;

    /// <summary>The stars on <paramref name="path"/> (0: none): shown at once, then the core's word on them.</summary>
    public Task SetRatingAsync(string path, int rating)
    {
        if (!Markable(path))
        {
            return Task.CompletedTask;
        }
        rating = Math.Clamp(rating, 0, 5);
        var mark = (tracks.GetValueOrDefault(path) ?? new Mark()) with { Rating = rating };
        if (mark.Fav || mark.Rating != 0)
        {
            tracks[path] = mark;
        }
        else
        {
            tracks.Remove(path);
        }
        Changed?.Invoke();
        return SettleAsync(api.MarkRatingAsync(path, rating));
    }

    /// <summary>The album (by its library id) carries the listener's heart.</summary>
    public bool IsAlbumFavorite(string id) => albums.ContainsKey(id);

    /// <summary>What is marked now, as a copy: for the library's lists, worked out off the UI thread.</summary>
    public MarkSnapshot Snapshot() => new(
        tracks.Where(t => t.Value.Fav).Select(t => t.Key).ToHashSet(),
        albums.Keys.ToHashSet(),
        tracks.Where(t => t.Value.Rating != 0).ToDictionary(t => t.Key, t => t.Value.Rating));

    /// <summary>
    /// A track that can carry a mark: a file, not a streaming service's track (those have that
    /// service's own favourites), not a track on the network (a media server's, a share's: played
    /// where it is) and not a playlist line whose file was never found.
    /// </summary>
    public static bool Markable(string? path) =>
        !string.IsNullOrEmpty(path) && !ServiceTrack().IsMatch(path) && !Network.IsNetworkPath(path) && !path.StartsWith("missing:", StringComparison.Ordinal);

    /// <summary>
    /// Fetches everything marked: at the start, and when the core says the marks changed without
    /// us (the phone remote, the API, a scan). Nothing to show yet on failure: the next change or
    /// announcement asks again.
    /// </summary>
    public async Task LoadAsync()
    {
        Marks all;
        try
        {
            all = await api.MarksAsync().ConfigureAwait(false);
        }
        catch (Exception)
        {
            await ui.Resume();
            return;
        }
        await ui.Resume();
        rev = all.Rev;
        tracks = new Dictionary<string, Mark>(all.Tracks);
        albums = new Dictionary<string, AlbumMark>(all.Albums);
        Changed?.Invoke();
    }

    /// <summary><see cref="LoadAsync"/>, unless they have been fetched: for what goes by them at the start.</summary>
    public Task LoadedOnceAsync() => rev < 0 ? LoadAsync() : Task.CompletedTask;

    /// <summary>The heart on <paramref name="path"/>: shown at once, then the core's word on it.</summary>
    public Task SetFavoriteAsync(string path, bool on)
    {
        if (!Markable(path))
        {
            return Task.CompletedTask;
        }
        var mark = (tracks.GetValueOrDefault(path) ?? new Mark()) with
        {
            Fav = on,
            At = on ? DateTimeOffset.UtcNow.ToUnixTimeSeconds() : 0,
        };
        if (mark.Fav || mark.Rating != 0)
        {
            tracks[path] = mark;
        }
        else
        {
            tracks.Remove(path);
        }
        Changed?.Invoke();
        return SettleAsync(api.MarkFavoriteAsync(path, on));
    }

    /// <summary>The heart on the album <paramref name="id"/> (the album page's, beside its title): shown at once, then the core's word on it.</summary>
    public Task SetAlbumFavoriteAsync(string id, bool on)
    {
        if (on)
        {
            albums[id] = new AlbumMark { At = DateTimeOffset.UtcNow.ToUnixTimeSeconds() };
        }
        else
        {
            albums.Remove(id);
        }
        Changed?.Invoke();
        return SettleAsync(api.MarkAlbumAsync(id, on));
    }

    /// <summary>
    /// Waits for the core's word on a change shown already. Its revision is the one after ours
    /// (or ours: nothing changed) unless something else changed meanwhile, or the change couldn't
    /// be saved: then what it has is fetched and shown instead.
    /// </summary>
    private async Task SettleAsync(Task<long> change)
    {
        long? answer;
        try
        {
            answer = await change.ConfigureAwait(false);
        }
        catch (Exception)
        {
            answer = null;
        }
        await ui.Resume();
        if (answer is long r && (r == rev || r == rev + 1))
        {
            rev = r;
        }
        else
        {
            await LoadAsync();
        }
    }

    [GeneratedRegex(@"^(qobuz|tidal):track:\d+$")]
    private static partial Regex ServiceTrack();
}
