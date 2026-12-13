using BitSpring.Model;

namespace BitSpring.Tests;

// The Folders section's and the network's track orders (FolderSort.cs; Android's FolderSortTest.kt;
// 4PDA: "sort the tracks of a folder").

public sealed class FolderSortTests
{
    private static readonly TextOrder Order = TextOrder.English;

    private static LibTrack T(string file, string title, int? n = null, int? disc = null, string? artist = null, string? album = null, string? year = null, double secs = 200, int? bits = 16, int rate = 44100) => new()
    {
        Path = $@"D:\m\{file}",
        Title = title,
        Artist = artist,
        Album = album,
        Year = year,
        TrackNumber = n,
        DiscNumber = disc,
        Duration = secs,
        SampleRate = rate,
        Bits = bits,
        Format = "FLAC",
        Lossless = true,
    };

    // A folder as its files are named: the names don't follow the tags.
    private static readonly LibTrack[] Folder =
    [
        T("a.flac", "Zebra", n: 3, artist: "Beta", album: "Two", year: "2001", secs: 100),
        T("b.flac", "apple", n: 1, artist: "alpha", album: "One", year: "1999", secs: 300, bits: 24, rate: 96000),
        T("c.flac", "Mango", n: 2, artist: "Gamma", album: "One", year: "2010", secs: 200),
    ];

    private static List<string> Titles(FolderSort sort, IReadOnlyList<LibTrack>? tracks = null) =>
        [.. FolderSorts.SortFolderTracks(tracks ?? Folder, sort, Order).Select(t => t.Title)];

    [Fact]
    public void NameKeepsTheFoldersOwnOrder()
    {
        // (The Folders section's files by name, a media server's own order: as they came.)
        Assert.Same(Folder, FolderSorts.SortFolderTracks(Folder, FolderSort.Name, Order));
        Assert.Equal(FolderSort.Name, FolderSorts.Of(null));
        Assert.Equal(FolderSort.Name, FolderSorts.Of("gone"));
        Assert.Equal(FolderSort.Name, FolderSorts.Of("1"));
        Assert.Equal(FolderSort.Year, FolderSorts.Of("year"));
        Assert.Equal(["name", "number", "title", "artist", "album", "year", "duration", "format", "added"], FolderSorts.All.Select(s => s.Name()));
    }

    [Fact]
    public void TextAndNumbersFromTheFirst()
    {
        Assert.Equal(["apple", "Mango", "Zebra"], Titles(FolderSort.Number));
        Assert.Equal(["apple", "Mango", "Zebra"], Titles(FolderSort.Title));
        Assert.Equal(["apple", "Zebra", "Mango"], Titles(FolderSort.Artist));
        Assert.Equal(["apple", "Zebra", "Mango"], Titles(FolderSort.Year));
        // Album ties in album order: disc, then track number.
        Assert.Equal(["apple", "Mango", "Zebra"], Titles(FolderSort.Album));
    }

    [Fact]
    public void LengthAndFormatFromTheLargest()
    {
        Assert.Equal(["apple", "Mango", "Zebra"], Titles(FolderSort.Duration));
        Assert.Equal("apple", Titles(FolderSort.Format)[0]);
    }

    [Fact]
    public void TheArtistIsTheAlbumArtistFirst()
    {
        LibTrack[] guests =
        [
            T("1.flac", "one", artist: "Zed") with { AlbumArtist = "Band" },
            T("2.flac", "two", artist: "Abe"),
        ];
        Assert.Equal(["two", "one"], Titles(FolderSort.Artist, guests));
    }

    [Fact]
    public void DiscsBeforeTrackNumbersAndUntaggedLast()
    {
        LibTrack[] discs =
        [
            T("1.flac", "d2t1", n: 1, disc: 2, album: "X"),
            T("2.flac", "d1t2", n: 2, disc: 1, album: "X"),
            T("3.flac", "d1t1", n: 1, disc: 1, album: "X"),
        ];
        Assert.Equal(["d1t1", "d1t2", "d2t1"], Titles(FolderSort.Number, discs));
        Assert.Equal(["d1t1", "d1t2", "d2t1"], Titles(FolderSort.Album, discs));
        // A track without a number stays where the folder had it, after the numbered ones.
        LibTrack[] loose = [T("0.flac", "intro", disc: 2), T("1.flac", "two", n: 2), T("2.flac", "one", n: 1), T("3.flac", "outro")];
        Assert.Equal(["one", "two", "intro", "outro"], Titles(FolderSort.Number, loose));

        LibTrack[] someUntagged = [T("1.flac", "no year"), T("2.flac", "old", year: "1970"), T("3.flac", "new", year: "2020")];
        Assert.Equal(["old", "new", "no year"], Titles(FolderSort.Year, someUntagged));
    }

    [Fact]
    public void AMediaServersTracksByTheirTags()
    {
        static NetEntry E(string id, string title, int? n = null, int? year = null) => new() { Kind = "track", Id = $"http://nas/{id}", Title = title, TrackNumber = n, Year = year };
        // A server's "Recently added": its own order until another is chosen.
        NetEntry[] listed = [E("3", "c", n: 3, year: 2020), E("1", "a", n: 1), E("2", "b", n: 2, year: 1990)];
        Assert.Same(listed, FolderSorts.SortNetTracks(listed, FolderSort.Name, Order));
        Assert.Equal(["a", "b", "c"], FolderSorts.SortNetTracks(listed, FolderSort.Number, Order).Select(e => e.Title));
        // The entries themselves come back (what Play and the queue take), untagged last.
        var byYear = FolderSorts.SortNetTracks(listed, FolderSort.Year, Order);
        Assert.Equal(["http://nas/2", "http://nas/3", "http://nas/1"], byYear.Select(e => e.Id));
        Assert.Same(listed[2], byYear[0]);
        // Two entries with the same tags stay apart.
        NetEntry[] twins = [E("x", "same"), E("y", "same")];
        Assert.Equal(["http://nas/x", "http://nas/y"], FolderSorts.SortNetTracks(twins, FolderSort.Title, Order).Select(e => e.Id).Order());
    }

    [Fact]
    public void TheNetworkHasNoFormatOrAddedOrder()
    {
        // (A media server's entries carry "FLAC" or "MP3", no bits or rate to order by, and no file time.)
        Assert.DoesNotContain(FolderSort.Format, FolderSorts.Network);
        Assert.DoesNotContain(FolderSort.Added, FolderSorts.Network);
        Assert.Equal(FolderSorts.All.Count - 2, FolderSorts.Network.Count);
        // Its own order is the server's, not the files'.
        Assert.Equal("lib.trackSort.server", FolderSort.Name.LabelKey(server: true));
        Assert.Equal("lib.trackSort.name", FolderSort.Name.LabelKey(server: false));
        Assert.Equal("lib.trackSort.duration", FolderSort.Duration.LabelKey(server: true));
    }

    [Fact]
    public void AddedPutsTheNewestFilesFirst()
    {
        // 4PDA (KoltsOFF_KF): "by date added, the latest first". Same time: the folder's own order.
        LibTrack[] files =
        [
            T("a.flac", "old") with { Mtime = 100 },
            T("b.flac", "newest") with { Mtime = 300 },
            T("c.flac", "same 1") with { Mtime = 200 },
            T("d.flac", "same 2") with { Mtime = 200 },
        ];
        Assert.Equal(["newest", "same 1", "same 2", "old"], Titles(FolderSort.Added, files));
        Assert.Equal(FolderSort.Added, FolderSorts.Of("added"));
        // Worded as the albums' order is.
        Assert.Equal("lib.sort.added", FolderSort.Added.LabelKey(server: false));
        // A media server's entries have no file time: they stay in the server's order.
        NetEntry[] listed = [new() { Kind = "track", Id = "http://nas/1", Title = "a" }, new() { Kind = "track", Id = "http://nas/2", Title = "b" }];
        Assert.Same(listed, FolderSorts.SortNetTracks(listed, FolderSort.Added, Order));
    }

    [Fact]
    public void EveryChoiceIsWorded()
    {
        var s = Texts.English;
        foreach (var sort in FolderSorts.All)
        {
            Assert.NotEqual(sort.LabelKey(false), s.T(sort.LabelKey(false)));
        }
        Assert.NotEqual("lib.trackSort.server", s.T("lib.trackSort.server"));
        Assert.NotEqual("lib.trackSortLabel", s.T("lib.trackSortLabel"));
    }

    [Fact]
    public void PlayingAFolderSortsEachFolderOnItsOwn()
    {
        var tree = FolderTree.Build(
            [
                T(@"Album\1.flac", "b", n: 2),
                T(@"Album\2.flac", "a", n: 1),
                T("x.flac", "z", n: 1),
                T("y.flac", "y", n: 2),
            ],
            [@"D:\m"],
            Order,
            _ => false);
        var top = tree.Find(@"D:\m")!;
        Assert.Equal(["b", "a", "z", "y"], top.AllTracks().Select(t => t.Title));
        // The folders first as before, each folder's own tracks in the order chosen.
        Assert.Equal(["a", "b", "y", "z"], top.AllTracks(own => FolderSorts.SortFolderTracks(own, FolderSort.Title, Order)).Select(t => t.Title));
        Assert.Equal(["a", "b", "z", "y"], top.AllTracks(own => FolderSorts.SortFolderTracks(own, FolderSort.Number, Order)).Select(t => t.Title));
    }
}
