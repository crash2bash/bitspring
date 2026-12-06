using BitSpring.Model;

namespace BitSpring.Tests;

// The library's queries (LibraryQuery.cs) over small hand-made libraries: the search, the filters,
// the orders, the groups, as Library.svelte and TrackTable.svelte work them out.

public sealed class LibraryQueryTests
{
    private static LibTrack Track(string path, string title, string? artist, string? album, string albumId, int? number = null, int? disc = null,
        string? year = null, double secs = 200, int rate = 44100, int? bits = 16, string format = "FLAC", long mtime = 0) => new()
        {
            Path = path,
            Title = title,
            Artist = artist,
            AlbumArtist = artist,
            Album = album,
            Year = year,
            TrackNumber = number,
            DiscNumber = disc,
            Duration = secs,
            SampleRate = rate,
            Bits = bits,
            Format = format,
            Lossless = format != "MP3",
            Mtime = mtime,
            AlbumId = albumId,
            HiRes = format != "MP3" && (rate > 48000 || bits > 16),
        };

    private static Album AlbumOf(string id, string title, string artist, string? year, string? genre, IReadOnlyList<int> tracks, bool hiRes = false) => new()
    {
        Id = id,
        Title = title,
        Artist = artist,
        Year = year,
        Genre = genre,
        Tracks = tracks,
        HiRes = hiRes,
        TrackCount = tracks.Count,
    };

    /// <summary>Five albums: names with case, accents and numbers, an untagged artist, no genre.</summary>
    private static LibraryIndex Sample()
    {
        List<LibTrack> tracks =
        [
            Track(@"D:\M\a\1.flac", "Zebra", "Émile", "Beta", "b", 1, year: "2010", mtime: 10),
            Track(@"D:\M\a\2.flac", "apple", "Émile", "Beta", "b", 2, year: "2010", mtime: 30, rate: 96000, bits: 24),
            Track(@"D:\M\c\1.flac", "Track 10", "adam", "Alpha", "a", 10, year: "2020", mtime: 20),
            Track(@"D:\M\c\2.flac", "Track 2", "adam", "Alpha", "a", 2, year: "2020", mtime: 20),
            Track(@"D:\M\u\1.mp3", "Untitled", null, "Gamma", "u", null, format: "MP3", bits: null, mtime: 5),
            Track(@"D:\M\d\1.flac", "Delta one", "Bob", "Delta", "d", 1, year: "1999", mtime: 1),
        ];
        List<Album> albums =
        [
            AlbumOf("b", "Beta", "Émile", "2010", "Jazz", [0, 1], hiRes: true),
            AlbumOf("a", "Alpha", "adam", "2020", "rock", [3, 2]),
            AlbumOf("u", "Gamma", Library.UnknownArtist, null, null, [4]),
            AlbumOf("d", "Delta", "Bob", "1999", "Rock", [5]),
        ];
        return new LibraryIndex(albums, tracks, TextOrder.English, "Unknown artist");
    }

    private static List<string> Titles(IEnumerable<AlbumRow> rows) => [.. rows.Select(r => r.Album.Title)];

    [Fact]
    public void TextOrderIgnoresCaseAndAccentsAndCountsNumbers()
    {
        var o = TextOrder.English;
        Assert.Equal(0, o.Compare("Émile", "emile"));
        Assert.True(o.Compare("Track 2", "Track 10") < 0);
        Assert.True(o.Compare("adam", "Bob") < 0);
        Assert.True(o.Same("ÉMILE", "emile"));
        Assert.False(o.Same(null, "a"));
        var ranks = o.Ranks(["b", "B", "a", "Track 10", "Track 9"]);
        Assert.Equal(ranks["b"], ranks["B"]);
        Assert.True(ranks["a"] < ranks["b"]);
        Assert.True(ranks["Track 9"] < ranks["Track 10"]);
    }

    [Fact]
    public void AlbumsByArtistPutTheUntaggedLast()
    {
        var shown = Library.VisibleAlbums(Sample(), new LibFilter(), AlbumSort.Artist, MarkSnapshot.None);
        Assert.Equal(["Alpha", "Delta", "Beta", "Gamma"], Titles(shown));
    }

    [Fact]
    public void AlbumsByTitleYearAndRecentlyAdded()
    {
        var idx = Sample();
        Assert.Equal(["Alpha", "Beta", "Delta", "Gamma"], Titles(Library.VisibleAlbums(idx, new LibFilter(), AlbumSort.Title, MarkSnapshot.None)));
        // The newest year first; no year last (an empty text sorts first, so last when turned round).
        Assert.Equal(["Alpha", "Beta", "Delta", "Gamma"], Titles(Library.VisibleAlbums(idx, new LibFilter(), AlbumSort.Year, MarkSnapshot.None)));
        // By the newest file of each album.
        Assert.Equal(["Beta", "Alpha", "Gamma", "Delta"], Titles(Library.VisibleAlbums(idx, new LibFilter(), AlbumSort.Added, MarkSnapshot.None)));
    }

    [Fact]
    public void TheSearchLooksInTitleArtistGenreAndYear()
    {
        var idx = Sample();
        List<string> Find(string q) => Titles(Library.VisibleAlbums(idx, new LibFilter(Term: Library.SearchTerm(q)), AlbumSort.Title, MarkSnapshot.None));
        Assert.Equal(["Beta"], Find("  JAZZ "));
        Assert.Equal(["Alpha", "Delta"], Find("rock"));
        Assert.Equal(["Delta"], Find("1999"));
        Assert.Equal(["Gamma"], Find("unknown"));
        Assert.Empty(Find("nothing like it"));
    }

    [Fact]
    public void HiResAndFavouritesFilterAlbums()
    {
        var idx = Sample();
        Assert.Equal(["Beta"], Titles(Library.VisibleAlbums(idx, new LibFilter(HiResOnly: true), AlbumSort.Title, MarkSnapshot.None)));
        // An album shows under the heart for its own heart or for a heart on any of its tracks.
        var marks = new MarkSnapshot(new HashSet<string> { @"D:\M\c\1.flac" }, new HashSet<string> { "d" }, new Dictionary<string, int>());
        Assert.Equal(["Alpha", "Delta"], Titles(Library.VisibleAlbums(idx, new LibFilter(FavOnly: true), AlbumSort.Title, marks)));
    }

    [Fact]
    public void GroupsInNameOrderUnnamedLast()
    {
        var shown = Library.VisibleAlbums(Sample(), new LibFilter(), AlbumSort.Artist, MarkSnapshot.None);
        var artists = Library.GroupAlbums(shown, byGenre: false);
        Assert.Equal(["adam", "Bob", "Émile", Library.UnknownArtist], artists.Select(g => g.Name));
        var genres = Library.GroupAlbums(shown, byGenre: true);
        // "rock" and "Rock" are kept apart as tagged, side by side (equal in the order: then as written); no genre last.
        Assert.Equal(["Jazz", "Rock", "rock", Library.NoGenre], genres.Select(g => g.Name));
    }

    [Fact]
    public void TracksSortByColumnWithTheEmptyLast()
    {
        var idx = Sample();
        var rows = Library.VisibleTracks(idx, new LibFilter(), MarkSnapshot.None);
        List<string> By(TrackSort key, bool asc, IReadOnlyDictionary<string, double>? dr = null) =>
            [.. Library.SortTracks(rows, key, asc, MarkSnapshot.None, dr).Select(r => r.Track.Title)];
        Assert.Equal(["apple", "Delta one", "Track 2", "Track 10", "Untitled", "Zebra"], By(TrackSort.Title, true));
        Assert.Equal(["Zebra", "Untitled", "Track 10", "Track 2", "Delta one", "apple"], By(TrackSort.Title, false));
        // The untagged artist last, whichever way; within an artist, the album order.
        Assert.Equal(["Track 2", "Track 10", "Delta one", "Zebra", "apple", "Untitled"], By(TrackSort.Artist, true));
        Assert.Equal("Untitled", By(TrackSort.Artist, false)[^1]);
        // DR: the measured ones, the rest last.
        var dr = new Dictionary<string, double> { [@"D:\M\a\1.flac"] = 8, [@"D:\M\d\1.flac"] = 14 };
        Assert.Equal(["Delta one", "Zebra"], By(TrackSort.Dr, false, dr).Take(2));
        Assert.Equal(["Zebra", "Delta one"], By(TrackSort.Dr, true, dr).Take(2));
    }

    [Fact]
    public void TracksFilterBySearchHiResAndHeart()
    {
        var idx = Sample();
        Assert.Equal(["apple"], Library.VisibleTracks(idx, new LibFilter(HiResOnly: true), MarkSnapshot.None).Select(r => r.Track.Title));
        Assert.Equal(["Track 10", "Track 2"], Library.VisibleTracks(idx, new LibFilter(Term: "track"), MarkSnapshot.None).Select(r => r.Track.Title));
        var marks = new MarkSnapshot(new HashSet<string> { @"D:\M\u\1.mp3" }, new HashSet<string>(), new Dictionary<string, int>());
        Assert.Equal(["Untitled"], Library.VisibleTracks(idx, new LibFilter(FavOnly: true), marks).Select(r => r.Track.Title));
    }

    [Fact]
    public void PickingAColumnTurnsOrStarts()
    {
        Assert.Equal((TrackSort.Title, false), Library.NextTrackSort(TrackSort.Title, true, TrackSort.Title));
        Assert.Equal((TrackSort.Album, true), Library.NextTrackSort(TrackSort.Title, false, TrackSort.Album));
        // Numbers from the largest.
        Assert.Equal((TrackSort.Duration, false), Library.NextTrackSort(TrackSort.Title, true, TrackSort.Duration));
        Assert.Equal((TrackSort.Fav, true), Library.NextTrackSort(TrackSort.Fav, true, TrackSort.Fav));
    }

    [Fact]
    public void DiscsSplitWhereTheNumberChanges()
    {
        var a = Track("a", "a", null, null, "x", 1, 1);
        var b = Track("b", "b", null, null, "x", 2, 1);
        var c = Track("c", "c", null, null, "x", 1, 2);
        var discs = Library.Discs([a, b, c]);
        Assert.Equal([1, 2], discs.Select(d => d.Number));
        Assert.Equal(2, discs[0].Tracks.Count);
        Assert.Single(Library.Discs([Track("n", "n", null, null, "x")]));
    }

    [Fact]
    public void GotoFindsTheAlbumByPathOrName()
    {
        var idx = Sample();
        var (album, result) = Library.ResolveGoto(new LibraryGoto(false, @"D:\M\c\2.flac", null, null), idx);
        Assert.Equal("Alpha", album?.Title);
        Assert.IsType<GotoResult.OpenAlbum>(result);
        // From outside the library: by name, in the UI language's order.
        (album, _) = Library.ResolveGoto(new LibraryGoto(false, @"X:\elsewhere.flac", "EMILE", "beta"), idx);
        Assert.Equal("Beta", album?.Title);
        Assert.Equal(new GotoResult.ShowArtist("Bob"), Library.ResolveGoto(new LibraryGoto(true, @"D:\M\d\1.flac", null, null), idx).Result);
        Assert.Equal(new GotoResult.Search("Nowhere"), Library.ResolveGoto(new LibraryGoto(false, @"X:\n.flac", null, "Nowhere"), idx).Result);
        Assert.IsType<GotoResult.Nothing>(Library.ResolveGoto(new LibraryGoto(true, @"X:\n.flac", null, null), idx).Result);
    }

    [Fact]
    public void SettingsWordsReadBack()
    {
        Assert.Equal("albums", LibView.Albums.Name());
        Assert.Equal(LibView.Folders, LibraryWire.Parse("folders", LibView.Albums));
        Assert.Equal(AlbumSort.Added, LibraryWire.Parse("added", AlbumSort.Artist));
        Assert.Equal(TrackSort.Artist, LibraryWire.Parse("nonsense", TrackSort.Artist));
        Assert.Equal("col.duration", TrackSort.Duration.LabelKey());
    }

    [Fact]
    public void FolderPlacesAsTheUserSaysThem()
    {
        Assert.Equal(@"E:\", FolderPlace.Parent(@"E:\Music"));
        Assert.Equal(@"E:\Music", FolderPlace.Parent(@"E:\Music\Album"));
        Assert.Equal(@"E:\", FolderPlace.Parent(@"E:\"));
        Assert.Equal("Music", FolderPlace.Name(@"C:\Users\Alex\Music"));
        Assert.True(FolderPlace.IsInside(@"D:\a\b\c.flac", @"D:\a\b"));
        Assert.False(FolderPlace.IsInside(@"D:\a\bc", @"D:\a\b"));
        // An album's own folder can be skipped; a library folder itself is the dialog's.
        Assert.Equal(@"D:\M\a", FolderPlace.AlbumFolder([@"D:\M\a\1.flac", @"D:\M\a\2.flac"], [@"D:\M"]));
        Assert.Null(FolderPlace.AlbumFolder([@"D:\M\1.flac"], [@"D:\M"]));
        Assert.Equal(@"D:\M\x", FolderPlace.AlbumFolder([@"D:\M\x\cd1\1.flac", @"D:\M\x\cd2\1.flac"], [@"D:\M"]));
    }
}
