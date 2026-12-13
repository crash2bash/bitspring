using System.Globalization;

namespace BitSpring.Model;

// The orders of a folder's tracks (Android's FolderSort.kt): in the Folders section
// (lib.folderSort) and in a folder of a media server (net.sort). Name is the folder's own order:
// the files by name in the Folders section, the server's order on a media server (which may be
// "recently added", or an album's track order). Added: the newest files first, by the time the
// file last changed (as the albums' "recently added"); not on the network, whose tracks carry
// none. The others are the Tracks list's, the same way up as its column heads start
// (Library.NextTrackSort): text and numbers from the first, length and format from the largest.

/// <summary>The orders of a folder's tracks, in the order the menu offers them.</summary>
public enum FolderSort
{
    Name,
    Number,
    Title,
    Artist,
    Album,
    Year,
    Duration,
    Format,
    Added,
}

/// <summary>The folder orders' words and the sorting itself: plain functions, for the UI thread, the background and the tests.</summary>
public static class FolderSorts
{
    /// <summary>Every order, as the Folders section offers them.</summary>
    public static readonly IReadOnlyList<FolderSort> All = Enum.GetValues<FolderSort>();

    /// <summary>A media server's: no Format (its tracks carry no bits or rate, only "FLAC", "MP3") and no Added (no file time).</summary>
    public static readonly IReadOnlyList<FolderSort> Network = [.. All.Where(s => s is not (FolderSort.Format or FolderSort.Added))];

    /// <summary>The settings' word: "name", "number", ... (the other apps' ids).</summary>
    public static string Name(this FolderSort sort) => sort.ToString().ToLowerInvariant();

    /// <summary>The order a setting names; anything else (none, a word from a newer app): the folder's own.</summary>
    public static FolderSort Of(string? id) => All.FirstOrDefault(s => s.Name() == id, FolderSort.Name);

    /// <summary>The Tracks list's order it sorts by; null for the folder's own.</summary>
    public static TrackSort? Track(this FolderSort sort) => sort switch
    {
        FolderSort.Number => TrackSort.Number,
        FolderSort.Title => TrackSort.Title,
        FolderSort.Artist => TrackSort.Artist,
        FolderSort.Album => TrackSort.Album,
        FolderSort.Year => TrackSort.Year,
        FolderSort.Duration => TrackSort.Duration,
        FolderSort.Format => TrackSort.Format,
        _ => null,
    };

    /// <summary>The menu's words for it (<c>lib.trackSort.*</c>): the folder's own order is "by file name", or on a media server "as on the server"; Added is "recently added", as the albums' order says it.</summary>
    public static string LabelKey(this FolderSort sort, bool server) => sort switch
    {
        FolderSort.Name => server ? "lib.trackSort.server" : "lib.trackSort.name",
        FolderSort.Added => "lib.sort.added",
        _ => $"lib.trackSort.{sort.Name()}",
    };

    /// <summary>
    /// A folder's <paramref name="tracks"/> (in the folder's own order) in <paramref name="sort"/>'s:
    /// <see cref="FolderSort.Name"/> leaves them as they are (the same list); <see cref="FolderSort.Added"/>
    /// puts the newest files first; the others sort as the Tracks list does, untagged tracks last,
    /// ties in album order.
    /// </summary>
    public static IReadOnlyList<LibTrack> SortFolderTracks(IReadOnlyList<LibTrack> tracks, FolderSort sort, TextOrder order)
    {
        // (Stable: files of the same time keep the folder's own order.)
        if (sort == FolderSort.Added && tracks.Count >= 2)
        {
            return [.. tracks.OrderByDescending(t => t.Mtime)];
        }
        if (sort.Track() is not { } by || tracks.Count < 2)
        {
            return tracks;
        }
        // A folder is mostly one album, maybe of several discs: its numbers go disc by disc (the
        // Tracks list's number column doesn't: there it is the number alone). Untagged ones keep
        // their place, last (OrderBy keeps the order of ties).
        if (sort == FolderSort.Number)
        {
            return [.. tracks.OrderBy(t => t.TrackNumber is null).ThenBy(t => t.TrackNumber is null ? 0 : t.DiscNumber ?? 1).ThenBy(t => t.TrackNumber ?? 0)];
        }
        var rank = order.Ranks(tracks.SelectMany(t => new[] { t.Title, t.ArtistOf, t.Album ?? "", t.Year ?? "" }));
        int Key(string s) => rank.GetValueOrDefault(s);
        var rows = tracks.Select((t, i) => new TrackRow(t, "", Key(t.Title), t.ArtistOf, Key(t.ArtistOf), Key(t.Album ?? ""), Key(t.Year ?? ""), i));
        var (_, ascending) = Library.NextTrackSort(TrackSort.Fav, true, by);
        return [.. Library.SortTracks(rows, by, ascending, MarkSnapshot.None).Select(r => r.Track)];
    }

    /// <summary>A folder's tracks on a media server (<paramref name="tracks"/>: in the server's order) in <paramref name="sort"/>'s, by the tags the server sent.</summary>
    public static IReadOnlyList<NetEntry> SortNetTracks(IReadOnlyList<NetEntry> tracks, FolderSort sort, TextOrder order)
    {
        if (sort.Track() is null || sort == FolderSort.Added || tracks.Count < 2)
        {
            return tracks;
        }
        // (By the very track made for each: two entries with the same tags are equal records.)
        var of = new Dictionary<LibTrack, NetEntry>(tracks.Count, ReferenceEqualityComparer.Instance);
        var labels = tracks.Select(e =>
        {
            var t = Label(e);
            of[t] = e;
            return t;
        }).ToList();
        return [.. SortFolderTracks(labels, sort, order).Select(t => of[t])];
    }

    /// <summary>An entry as a library track, for the sort: its address, its tags.</summary>
    private static LibTrack Label(NetEntry e) => new()
    {
        Path = e.Id,
        Title = e.Title,
        Artist = e.Artist ?? e.AlbumArtist,
        AlbumArtist = e.AlbumArtist,
        Album = e.Album,
        Genre = e.Genre,
        Year = e.Year?.ToString(CultureInfo.InvariantCulture),
        TrackNumber = e.TrackNumber,
        DiscNumber = e.DiscNumber,
        Duration = e.Duration ?? 0,
        Format = e.Format ?? "",
    };
}
