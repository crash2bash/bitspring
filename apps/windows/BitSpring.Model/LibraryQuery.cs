using System.Globalization;

namespace BitSpring.Model;

// What the library's lists show, worked out as Library.svelte and TrackTable.svelte do it (the
// Apple app's LibraryQuery.swift, Android's LibraryQuery.kt): the search, the hi-res and heart
// filters, the album and track orders, the artist and genre groups. Plain functions over plain
// data, so they run off the UI thread and in unit tests.

/// <summary>The library's sections (<c>lib.view</c> in the UI settings), in the order the section bar shows them.</summary>
public enum LibView
{
    Albums,
    Artists,
    Tracks,
    Genres,
    Folders,
    Playlists,
}

/// <summary>The album grid's orders (<c>lib.albumSort</c>).</summary>
public enum AlbumSort
{
    Artist,
    Title,
    Year,
    Added,
}

/// <summary>The track list's orders (<c>lib.trackSort</c>): TrackTable's columns.</summary>
public enum TrackSort
{
    Number,
    Title,
    Artist,
    Album,
    Year,
    Duration,
    Format,
    Dr,
    Rating,
    Fav,
}

/// <summary>The settings' words for the library's enums (the web UI's), and back.</summary>
public static class LibraryWire
{
    public static string Name(this LibView view) => view.ToString().ToLowerInvariant();

    public static string Name(this AlbumSort sort) => sort.ToString().ToLowerInvariant();

    public static string Name(this TrackSort sort) => sort.ToString().ToLowerInvariant();

    /// <summary>The column's name (<c>col.*</c>).</summary>
    public static string LabelKey(this TrackSort sort) => $"col.{sort.Name()}";

    public static T Parse<T>(string word, T fallback)
        where T : struct, Enum =>
        Enum.TryParse(word, ignoreCase: true, out T value) && Enum.IsDefined(value) ? value : fallback;
}

/// <summary>
/// The order of texts in the UI language, as the web's <c>Intl.Collator(tag, { numeric: true,
/// sensitivity: "base" })</c> has it: case and accents don't count, "Track 2" before "Track 10".
/// Every distinct text gets its place once (<see cref="Ranks"/>), and from then on a sort
/// compares numbers.
/// </summary>
public sealed class TextOrder(CultureInfo culture)
{
    private const CompareOptions Options =
        CompareOptions.IgnoreCase | CompareOptions.IgnoreNonSpace | CompareOptions.IgnoreWidth | CompareOptions.IgnoreKanaType | CompareOptions.NumericOrdering;

    private readonly CompareInfo compare = culture.CompareInfo;

    public static readonly TextOrder English = new(CultureInfo.GetCultureInfo("en"));

    public CultureInfo Culture { get; } = culture;

    /// <summary>The order of the UI language of <paramref name="strings"/>.</summary>
    public static TextOrder Of(Strings strings) => new(CultureInfo.GetCultureInfo(strings.Locale.Tag));

    public int Compare(string? a, string? b) => compare.Compare(a ?? "", b ?? "", Options);

    /// <summary>Equal in this order: the same text but for case and accents.</summary>
    public bool Same(string? a, string? b) => a is not null && b is not null && Compare(a, b) == 0;

    /// <summary>Each text's place among <paramref name="texts"/>; texts the order holds equal share one.</summary>
    public Dictionary<string, int> Ranks(IEnumerable<string> texts)
    {
        string[] sorted = [.. texts.Distinct()];
        Array.Sort(sorted, (a, b) => Compare(a, b));
        var ranks = new Dictionary<string, int>(sorted.Length);
        int rank = 0;
        for (int i = 0; i < sorted.Length; i++)
        {
            if (i > 0 && Compare(sorted[i - 1], sorted[i]) != 0)
            {
                rank++;
            }
            ranks[sorted[i]] = rank;
        }
        return ranks;
    }
}

/// <summary>An album of the index, with its sort keys made once.</summary>
public sealed record AlbumRow(Album Album, string Hay, int Artist, int Title, int Year, string Genre, int GenreKey, long Added, int Place);

/// <summary>A track of the index, with its sort keys made once.</summary>
public sealed record TrackRow(LibTrack Track, string Hay, int Title, string ArtistOf, int Artist, int Album, int Year, int Place);

/// <summary>
/// The library with its sort keys made once (per library and language): each search, filter or
/// order change then only compares numbers and looks in lower-case text.
/// </summary>
public sealed class LibraryIndex
{
    public static readonly LibraryIndex Empty = new([], [], TextOrder.English, "Unknown artist");

    /// <summary><paramref name="unknownLabel"/>: the untagged artist as shown (in the UI language), for the search.</summary>
    public LibraryIndex(IReadOnlyList<Album> albums, IReadOnlyList<LibTrack> tracks, TextOrder order, string unknownLabel)
    {
        Albums = albums;
        Tracks = tracks;
        Order = order;
        var texts = new List<string>(tracks.Count * 4 + albums.Count * 4);
        var added = new Dictionary<string, long>();
        var albumOfPath = new Dictionary<string, string>(tracks.Count);
        var trackOfPath = new Dictionary<string, int>(tracks.Count);
        var cueTitles = new Dictionary<string, string>();
        for (int i = 0; i < tracks.Count; i++)
        {
            var t = tracks[i];
            added[t.AlbumId] = Math.Max(added.GetValueOrDefault(t.AlbumId), t.Mtime);
            albumOfPath[t.Path] = t.AlbumId;
            trackOfPath[t.Path] = i;
            if (t.Path.Contains("#cue:", StringComparison.Ordinal))
            {
                cueTitles[t.Path] = t.Title;
            }
            texts.Add(t.Title);
            texts.Add(t.ArtistOf);
            texts.Add(t.Album ?? "");
            texts.Add(t.Year ?? "");
        }
        foreach (var a in albums)
        {
            texts.Add(a.Artist);
            texts.Add(a.Title);
            texts.Add(a.Year ?? "");
            texts.Add(a.Genre ?? Library.NoGenre);
        }
        var rank = order.Ranks(texts);
        int Key(string s) => rank.GetValueOrDefault(s);
        string Label(string artist) => artist == Library.UnknownArtist ? unknownLabel : artist;
        AlbumRows = [.. albums.Select((a, i) => new AlbumRow(
            a,
            $"{a.Title} {Label(a.Artist)} {a.Genre ?? ""} {a.Year ?? ""}".ToLowerInvariant(),
            Key(a.Artist), Key(a.Title), Key(a.Year ?? ""),
            a.Genre ?? Library.NoGenre, Key(a.Genre ?? Library.NoGenre), added.GetValueOrDefault(a.Id), i))];
        TrackRows = [.. tracks.Select((t, i) => new TrackRow(
            t,
            $"{t.Title} {t.Artist ?? ""} {t.Album ?? ""}".ToLowerInvariant(),
            Key(t.Title), t.ArtistOf, Key(t.ArtistOf), Key(t.Album ?? ""), Key(t.Year ?? ""), i))];
        AlbumOfPath = albumOfPath;
        TrackOfPath = trackOfPath;
        CueTitles = cueTitles;
        var byId = new Dictionary<string, Album>(albums.Count);
        foreach (var a in albums)
        {
            byId.TryAdd(a.Id, a);
        }
        AlbumById = byId;
    }

    public IReadOnlyList<Album> Albums { get; }
    public IReadOnlyList<LibTrack> Tracks { get; }
    public IReadOnlyList<AlbumRow> AlbumRows { get; }
    public IReadOnlyList<TrackRow> TrackRows { get; }
    /// <summary>Each track's album, by path.</summary>
    public IReadOnlyDictionary<string, string> AlbumOfPath { get; }
    /// <summary>Each track's place in <see cref="Tracks"/>, by path.</summary>
    public IReadOnlyDictionary<string, int> TrackOfPath { get; }
    public IReadOnlyDictionary<string, Album> AlbumById { get; }
    /// <summary>The titles of tracks the queue can't name by their files (a CUE sheet's tracks), by path.</summary>
    public IReadOnlyDictionary<string, string> CueTitles { get; }
    public TextOrder Order { get; }

    /// <summary>The tracks of <paramref name="album"/>, in play order.</summary>
    public IReadOnlyList<LibTrack> TracksOf(Album album) =>
        [.. album.Tracks.Where(i => i >= 0 && i < Tracks.Count).Select(i => Tracks[i])];
}

/// <summary>The filters the lists share.</summary>
public sealed record LibFilter(bool HiResOnly = false, bool FavOnly = false, string Term = "");

/// <summary>What the listener marked, as the lists need it: a copy, as the lists are worked out off the UI thread.</summary>
public sealed record MarkSnapshot(IReadOnlySet<string> FavTracks, IReadOnlySet<string> FavAlbums, IReadOnlyDictionary<string, int> Ratings)
{
    public static readonly MarkSnapshot None = new(new HashSet<string>(), new HashSet<string>(), new Dictionary<string, int>());

    public int Rating(string path) => Ratings.GetValueOrDefault(path);
}

/// <summary>A group of the Artists or Genres index: its name (as kept: shown through <c>GroupLabel</c>) and its albums.</summary>
public sealed record AlbumGroup(string Name, IReadOnlyList<Album> Albums);

/// <summary>One disc of an album: its number (null: untagged) and tracks, in play order.</summary>
public sealed record Disc(int? Number, IReadOnlyList<LibTrack> Tracks);

/// <summary>A request to show the album, artist or folder of what plays (api.ts's <c>LibraryGoto</c>; the folder: Android's).</summary>
public sealed record LibraryGoto(bool Artist, string Path, string? ArtistName, string? AlbumTitle)
{
    /// <summary>The folder its file is in, in the Folders section (a file the library doesn't know: its album, as without it).</summary>
    public bool Folder { get; init; }
}

/// <summary>Where a "go to" leads.</summary>
public abstract record GotoResult
{
    public sealed record OpenAlbum(Album Album) : GotoResult;

    public sealed record ShowArtist(string Name) : GotoResult;

    /// <summary>Not in the library: the albums, searched for this.</summary>
    public sealed record Search(string Text) : GotoResult;

    public sealed record Nothing : GotoResult;
}

/// <summary>The library's queries.</summary>
public static class Library
{
    /// <summary>The library's name for music without an artist tag (set by the engine).</summary>
    public const string UnknownArtist = "Unknown artist";

    /// <summary>Groups without a name (no genre tag): kept apart from any real name, and always last.</summary>
    public const string NoGenre = "\0no-genre";

    /// <summary>An untagged artist or no genre: such groups come last.</summary>
    public static bool Unnamed(string s) => s is UnknownArtist or NoGenre;

    /// <summary>The search as typed, ready to look for: trimmed, lower case; empty for none.</summary>
    public static string SearchTerm(string? query) => (query ?? "").Trim().ToLowerInvariant();

    /// <summary>How many favourite tracks each album has (only albums that have any).</summary>
    public static Dictionary<string, int> FavTracksIn(IEnumerable<string> favPaths, IReadOnlyDictionary<string, string> albumOfPath)
    {
        var counts = new Dictionary<string, int>();
        foreach (string p in favPaths)
        {
            if (albumOfPath.TryGetValue(p, out string? a))
            {
                counts[a] = counts.GetValueOrDefault(a) + 1;
            }
        }
        return counts;
    }

    /// <summary>
    /// The albums the grids show: hi-res only, favourites only (an album with its own heart or a
    /// heart on any of its tracks), the search; in <paramref name="sort"/>'s order.
    /// </summary>
    public static List<AlbumRow> VisibleAlbums(LibraryIndex index, LibFilter filter, AlbumSort sort, MarkSnapshot marks)
    {
        var favIn = filter.FavOnly ? FavTracksIn(marks.FavTracks, index.AlbumOfPath) : [];
        var list = index.AlbumRows.Where(r =>
            (!filter.HiResOnly || r.Album.HiRes)
            && (!filter.FavOnly || marks.FavAlbums.Contains(r.Album.Id) || favIn.ContainsKey(r.Album.Id))
            && (filter.Term.Length == 0 || r.Hay.Contains(filter.Term, StringComparison.Ordinal))).ToList();
        Comparison<AlbumRow> by = sort switch
        {
            AlbumSort.Title => (a, b) => a.Title.CompareTo(b.Title),
            AlbumSort.Year => (a, b) => b.Year.CompareTo(a.Year),
            AlbumSort.Added => (a, b) => b.Added.CompareTo(a.Added),
            _ => (a, b) => ByGroup(a.Album.Artist, a.Artist, b.Album.Artist, b.Artist) is int u and not 0 ? u : a.Year.CompareTo(b.Year),
        };
        list.Sort((a, b) => by(a, b) is int c and not 0 ? c : a.Place.CompareTo(b.Place));
        return list;
    }

    /// <summary>Unnamed groups last, then by name.</summary>
    private static int ByGroup(string a, int ak, string b, int bk)
    {
        int u = (Unnamed(a) ? 1 : 0) - (Unnamed(b) ? 1 : 0);
        return u != 0 ? u : ak.CompareTo(bk);
    }

    /// <summary>The visible albums by artist (or by genre), the groups in name order, unnamed last.</summary>
    public static List<AlbumGroup> GroupAlbums(IEnumerable<AlbumRow> visible, bool byGenre)
    {
        var keys = new Dictionary<string, int>();
        var members = new Dictionary<string, List<Album>>();
        var names = new List<string>();
        foreach (var r in visible)
        {
            string name = byGenre ? r.Genre : r.Album.Artist;
            if (!members.TryGetValue(name, out var list))
            {
                members[name] = list = [];
                names.Add(name);
                keys[name] = byGenre ? r.GenreKey : r.Artist;
            }
            list.Add(r.Album);
        }
        names.Sort((a, b) => ByGroup(a, keys[a], b, keys[b]) is int c and not 0 ? c : string.CompareOrdinal(a, b));
        return [.. names.Select(n => new AlbumGroup(n, members[n]))];
    }

    /// <summary>The tracks the list shows, before sorting: hi-res only, favourites only, the search.</summary>
    public static List<TrackRow> VisibleTracks(LibraryIndex index, LibFilter filter, MarkSnapshot marks) =>
        [.. index.TrackRows.Where(r =>
            (!filter.HiResOnly || r.Track.HiRes)
            && (!filter.FavOnly || marks.FavTracks.Contains(r.Track.Path))
            && (filter.Term.Length == 0 || r.Hay.Contains(filter.Term, StringComparison.Ordinal)))];

    /// <summary>
    /// TrackTable's order: by <paramref name="key"/>, ascending or not; tracks with nothing in a
    /// text column (untagged, or not measured for DR) last whichever way; ties in album order
    /// (album, disc, number, file). <paramref name="dr"/>: each measured track's DR, by path.
    /// </summary>
    public static List<TrackRow> SortTracks(IEnumerable<TrackRow> rows, TrackSort key, bool ascending, MarkSnapshot marks, IReadOnlyDictionary<string, double>? dr = null)
    {
        dr ??= new Dictionary<string, double>();
        int dir = ascending ? 1 : -1;
        Comparison<TrackRow> by = key switch
        {
            TrackSort.Number => (a, b) => (a.Track.TrackNumber ?? 999).CompareTo(b.Track.TrackNumber ?? 999),
            TrackSort.Title => (a, b) => a.Title.CompareTo(b.Title),
            TrackSort.Artist => (a, b) => a.Artist.CompareTo(b.Artist) is int c and not 0 ? c : a.Year.CompareTo(b.Year),
            TrackSort.Album => (a, b) => a.Album.CompareTo(b.Album),
            TrackSort.Year => (a, b) => a.Year.CompareTo(b.Year),
            TrackSort.Duration => (a, b) => a.Track.Duration.CompareTo(b.Track.Duration),
            TrackSort.Format => (a, b) => (a.Track.Bits ?? 0).CompareTo(b.Track.Bits ?? 0) is int c and not 0 ? c : a.Track.SampleRate.CompareTo(b.Track.SampleRate),
            TrackSort.Dr => (a, b) => dr.GetValueOrDefault(a.Track.Path).CompareTo(dr.GetValueOrDefault(b.Track.Path)),
            TrackSort.Rating => (a, b) => marks.Rating(a.Track.Path).CompareTo(marks.Rating(b.Track.Path)),
            // (Favourites together, then in album order.)
            _ => (_, _) => 0,
        };
        // Whether a row has a value in the sorted column: those without come last.
        Func<TrackRow, bool>? filled = key switch
        {
            TrackSort.Artist => r => r.ArtistOf.Length > 0,
            TrackSort.Album => r => !string.IsNullOrEmpty(r.Track.Album),
            TrackSort.Year => r => !string.IsNullOrEmpty(r.Track.Year),
            TrackSort.Dr => r => dr.ContainsKey(r.Track.Path),
            TrackSort.Rating => r => marks.Rating(r.Track.Path) != 0,
            TrackSort.Fav => r => marks.FavTracks.Contains(r.Track.Path),
            _ => null,
        };
        var list = rows.ToList();
        list.Sort((a, b) =>
        {
            if (filled is not null)
            {
                int f = (filled(a) ? 0 : 1) - (filled(b) ? 0 : 1);
                if (f != 0)
                {
                    return f;
                }
            }
            int c = dir * by(a, b);
            return c != 0 ? c : AlbumOrder(a, b);
        });
        return list;
    }

    private static int AlbumOrder(TrackRow a, TrackRow b)
    {
        int c = a.Album.CompareTo(b.Album);
        if (c != 0)
        {
            return c;
        }
        c = (a.Track.DiscNumber ?? 1).CompareTo(b.Track.DiscNumber ?? 1);
        if (c != 0)
        {
            return c;
        }
        c = (a.Track.TrackNumber ?? 999).CompareTo(b.Track.TrackNumber ?? 999);
        if (c != 0)
        {
            return c;
        }
        c = string.CompareOrdinal(a.Track.Path, b.Track.Path);
        return c != 0 ? c : a.Place.CompareTo(b.Place);
    }

    /// <summary>
    /// A column picked: the same one again turns the order round; another starts from the top
    /// (numbers from the largest: longest, best, most stars). The heart always puts favourites first.
    /// </summary>
    public static (TrackSort Sort, bool Ascending) NextTrackSort(TrackSort current, bool ascending, TrackSort picked) =>
        picked == TrackSort.Fav ? (TrackSort.Fav, true)
        : picked == current ? (current, !ascending)
        : (picked, picked is not (TrackSort.Duration or TrackSort.Format or TrackSort.Rating));

    /// <summary>
    /// Library.svelte's <c>show</c>: the playing file's own library entry knows its album; a file
    /// played from outside the library falls back to matching by name (equal in the UI language's
    /// order). Also answers the album found, whose filters must let it show.
    /// </summary>
    public static (Album? Album, GotoResult Result) ResolveGoto(LibraryGoto g, LibraryIndex index)
    {
        var same = index.Order.Same;
        var album = (index.AlbumOfPath.TryGetValue(g.Path, out string? id) ? index.AlbumById.GetValueOrDefault(id) : null)
            ?? index.Albums.FirstOrDefault(a => same(a.Title, g.AlbumTitle) && (g.ArtistName is null || same(a.Artist, g.ArtistName)));
        GotoResult result;
        if (!g.Artist)
        {
            result = album is not null ? new GotoResult.OpenAlbum(album)
                : g.AlbumTitle is { } title ? new GotoResult.Search(title)
                : new GotoResult.Nothing();
        }
        else
        {
            string? name = album?.Artist ?? index.Albums.FirstOrDefault(a => same(a.Artist, g.ArtistName))?.Artist;
            result = name is not null ? new GotoResult.ShowArtist(name)
                : g.ArtistName is { } artist ? new GotoResult.Search(artist)
                : new GotoResult.Nothing();
        }
        return (album, result);
    }

    /// <summary>An album's tracks by disc, in play order. One disc where the tags name only one (or none).</summary>
    public static List<Disc> Discs(IEnumerable<LibTrack> tracks)
    {
        var discs = new List<Disc>();
        var current = new List<LibTrack>();
        int? number = null;
        foreach (var t in tracks)
        {
            if (current.Count > 0 && (number ?? 1) != (t.DiscNumber ?? 1))
            {
                discs.Add(new Disc(number, current));
                current = [];
            }
            if (current.Count == 0)
            {
                number = t.DiscNumber;
            }
            current.Add(t);
        }
        if (current.Count > 0)
        {
            discs.Add(new Disc(number, current));
        }
        return discs;
    }
}
