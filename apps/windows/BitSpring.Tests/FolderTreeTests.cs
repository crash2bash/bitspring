using BitSpring.Model;

namespace BitSpring.Tests;

// The Folders section's tree (FolderTree.cs) and the library's words (LibraryWords.cs).

public sealed class FolderTreeTests
{
    private static LibTrack Track(string path, string album = "a", int rate = 44100, int? bits = 16, string format = "FLAC", double secs = 100) => new()
    {
        Path = path,
        Title = FolderPlace.Name(path),
        Duration = secs,
        SampleRate = rate,
        Bits = bits,
        Format = format,
        Lossless = format != "MP3",
        AlbumId = album,
        HiRes = format != "MP3" && (rate > 48000 || bits > 16),
    };

    private static FolderTree Sample() => FolderTree.Build(
        [
            Track(@"D:\Music\Quartet\Winter\10 Ten.flac", "w", 192000, 24),
            Track(@"D:\Music\Quartet\Winter\2 Two.flac", "w", 96000, 24),
            Track(@"D:\Music\Quartet\Summer\1 One.mp3", "s", 44100, null, "MP3"),
            Track(@"D:\Music\loose.flac", "l"),
            Track(@"E:\Hi-Res\Glass\1.flac", "g", 96000, 24),
            Track(@"D:\Music\Live.flac#cue:0-1", "c"),
            Track(@"D:\Music\Live.flac#cue:30000-2", "c"),
        ],
        [@"D:\Music", @"E:\Hi-Res\"],
        TextOrder.English,
        id => id != "s");

    [Fact]
    public void TheLibraryFoldersAreTheTops()
    {
        var tree = Sample();
        // (In name order: "Hi-Res" before "Music".)
        Assert.Equal([@"E:\Hi-Res", @"D:\Music"], tree.Roots.Select(r => r.Path));
        // Several library folders: the section starts with the list of them.
        Assert.Null(tree.Start);
        var music = tree.Find(@"D:\Music")!;
        Assert.Equal(["Quartet"], music.Folders.Select(f => f.Name));
        Assert.Equal(6, music.TrackCount);
        Assert.Null(tree.Up(music));
        Assert.Equal(music, tree.Up(tree.Find(@"D:\Music\Quartet")!));
    }

    [Fact]
    public void FilesInNameOrderCueTracksInSheetOrder()
    {
        var tree = Sample();
        Assert.Equal(["2 Two.flac", "10 Ten.flac"], tree.Find(@"D:\Music\Quartet\Winter")!.Tracks.Select(t => t.Title));
        var music = tree.Find(@"D:\Music")!;
        Assert.Equal([@"D:\Music\Live.flac#cue:0-1", @"D:\Music\Live.flac#cue:30000-2", @"D:\Music\loose.flac"], music.Tracks.Select(t => t.Path));
        Assert.True(music.Cue);
        // Everything below, the folders first.
        Assert.Equal(@"D:\Music\Quartet\Summer\1 One.mp3", music.AllTracks()[0].Path);
    }

    [Fact]
    public void AFolderSumsWhatIsBelow()
    {
        var tree = Sample();
        var quartet = tree.Find(@"D:\Music\Quartet")!;
        Assert.Equal(3, quartet.TrackCount);
        Assert.Equal(300, quartet.Duration);
        Assert.Equal((24, 192000), (quartet.MaxBits, quartet.MaxRate));
        Assert.True(quartet.HiRes);
        // FLAC and MP3: no one format; two albums: none to open.
        Assert.Null(quartet.Format);
        Assert.Null(quartet.AlbumId);
        var winter = tree.Find(@"D:\Music\Quartet\Winter")!;
        Assert.Equal("FLAC", winter.Format);
        Assert.Equal("w", winter.AlbumId);
        Assert.Equal("w", winter.CoverAlbum);
        // "s" has no cover: the folder above takes the next one's.
        Assert.Null(tree.Find(@"D:\Music\Quartet\Summer")!.CoverAlbum);
        Assert.Equal("w", quartet.CoverAlbum);
    }

    [Fact]
    public void NearestFindsTheFolderStillThere()
    {
        var tree = Sample();
        Assert.Equal(@"D:\Music\Quartet", tree.Nearest(@"D:\Music\Quartet\Gone\Deeper")!.Path);
        Assert.Null(tree.Nearest(@"Z:\Nowhere"));
        Assert.Null(tree.Nearest(null));
        Assert.Equal(@"D:\Music\Quartet\Winter", tree.FolderOf(@"D:\Music\Quartet\Winter\2 Two.flac")!.Path);
        Assert.Equal(@"D:\Music", tree.FolderOf(@"D:\Music\Live.flac#cue:0-1")!.Path);
    }

    [Fact]
    public void OneLibraryFolderStartsInside()
    {
        var tree = FolderTree.Build([Track(@"D:\Music\A\1.flac")], [@"D:\Music"], TextOrder.English, _ => false);
        Assert.Equal(@"D:\Music", tree.Start?.Path);
        Assert.Null(tree.Up(tree.Start!));
        Assert.Equal([@"D:\Music", @"D:\Music\A"], tree.Find(@"D:\Music\A")!.Chain().Select(f => f.Path));
    }

    [Fact]
    public void TheSearchFindsFoldersAndTracksBelow()
    {
        var tree = Sample();
        var (folders, tracks) = tree.Search(tree.Find(@"D:\Music"), "win");
        Assert.Equal([@"D:\Music\Quartet\Winter"], folders.Select(f => f.Path));
        Assert.Empty(tracks);
        (folders, tracks) = tree.Search(null, "glass");
        Assert.Equal([@"E:\Hi-Res\Glass"], folders.Select(f => f.Path));
        (_, tracks) = tree.Search(null, "TWO");
        Assert.Equal([@"D:\Music\Quartet\Winter\2 Two.flac"], tracks.Select(t => t.Path));
    }

    [Fact]
    public void AnArchiveIsAFolderOfItsTracks()
    {
        const string Zip = @"D:\Music\Kaleo - Surface Sounds.zip";
        var tree = FolderTree.Build(
            [
                Track($@"{Zip}\CD 1\02 Break My Baby.flac"),
                Track($@"{Zip}\CD 1\01 Brother Run Fast.flac"),
                Track($@"{Zip}\Bonus.rar\Image.flac#cue:0-100"),
                Track(@"D:\Music\Kaleo - A.B\1.flac"),
            ],
            [@"D:\Music"], TextOrder.English, _ => false);
        // Among the folders beside it, by its name with the extension (it is what the file is called).
        Assert.Equal(["Kaleo - A.B", "Kaleo - Surface Sounds.zip"], tree.Start!.Folders.Select(f => f.Name));
        var archive = tree.Find(Zip)!;
        Assert.Equal(["Bonus.rar", "CD 1"], archive.Folders.Select(f => f.Name));
        Assert.Equal(["01 Brother Run Fast.flac", "02 Break My Baby.flac"], archive.Folders[1].Tracks.Select(t => t.Title));
        Assert.Equal(3, archive.TrackCount);
        Assert.Same(archive.Folders[1], tree.FolderOf($@"{Zip}\CD 1\01 Brother Run Fast.flac"));
        Assert.Same(archive.Folders[0], tree.FolderOf($@"{Zip}\Bonus.rar\Image.flac#cue:0-100"));
    }

    [Fact]
    public void PlayAllGoesThroughTheSubfoldersInTheOrderShown()
    {
        var tree = FolderTree.Build(
            [Track(@"D:\Music\Spirit\2. Bonus CD\01.flac"), Track(@"D:\Music\Spirit\1. Main CD\01.flac"), Track(@"D:\Music\Spirit\liner.flac")],
            [@"D:\Music"], TextOrder.English, _ => false);
        var spirit = tree.Find(@"D:\Music\Spirit")!;
        Assert.Equal(["1. Main CD", "2. Bonus CD"], spirit.Folders.Select(f => f.Name));
        // The folders first, then the files right in the folder.
        Assert.Equal([@"D:\Music\Spirit\1. Main CD\01.flac", @"D:\Music\Spirit\2. Bonus CD\01.flac", @"D:\Music\Spirit\liner.flac"], spirit.AllTracks().Select(t => t.Path));
        Assert.Equal(3, tree.Start!.TrackCount);
    }

    [Fact]
    public void TheResolutionShownIsOneTracksNotAMixOfTwo()
    {
        var tree = FolderTree.Build(
            [Track(@"D:\Music\Mixed\a.flac", rate: 48000, bits: 24), Track(@"D:\Music\Mixed\b.flac", rate: 96000, bits: 16), Track(@"D:\Music\Mixed\Sub\c.dsf", rate: 2822400, bits: 1, format: "DSF")],
            [@"D:\Music"], TextOrder.English, _ => false);
        var mixed = tree.Find(@"D:\Music\Mixed")!;
        Assert.Equal((24, 48000), (mixed.MaxBits, mixed.MaxRate));
        // DSD alone shows as DSD.
        Assert.Equal((1, 2822400), (tree.Find(@"D:\Music\Mixed\Sub")!.MaxBits, tree.Find(@"D:\Music\Mixed\Sub")!.MaxRate));
    }

    [Fact]
    public void TheCoverIsTheFirstAlbumWithOneItsOwnFilesFirst()
    {
        var tree = FolderTree.Build(
            [Track(@"D:\Music\Artist\One\1.flac", "one"), Track(@"D:\Music\Artist\Two\1.flac", "two"), Track(@"D:\Music\Artist\x.flac", "own")],
            [@"D:\Music"], TextOrder.English, id => id is "two" or "own");
        Assert.Equal("own", tree.Find(@"D:\Music\Artist")!.CoverAlbum);
        Assert.Null(tree.Find(@"D:\Music\Artist\One")!.CoverAlbum);
        // The row shows a cover for a folder of files only; a folder of folders shows the folder sign.
        Assert.Equal("own", new FolderItem(tree.Find(@"D:\Music\Artist")!, "Artist", "").CoverAlbum);
        Assert.Null(new FolderItem(tree.Start!, "Music", "").CoverAlbum);
    }

    [Fact]
    public void ATrackOutsideTheLibraryFoldersHasItsOwnTop()
    {
        var tree = FolderTree.Build([Track(@"D:\Music\A\1.flac"), Track(@"F:\Elsewhere\x.dsf", rate: 2822400, bits: 1, format: "DSF")], [@"D:\Music"], TextOrder.English, _ => false);
        Assert.Equal(2, tree.Roots.Count);
        Assert.Equal(@"F:\Elsewhere", tree.FolderOf(@"F:\Elsewhere\x.dsf")?.Path);
    }

    [Fact]
    public void TheLibraryInWords()
    {
        var s = Texts.English;
        Assert.Equal("24/96", s.Resolution(24, 96000));
        Assert.Equal("16/44.1", s.Resolution(16, 44100));
        Assert.Equal("DSD64", s.Resolution(1, 2822400));
        var album = new Album { Id = "x", Title = "Strings in Winter", Artist = "Halvorsen Quartet", Year = "2021", Genre = "Chamber", Duration = 1597, MaxRate = 192000, MaxBits = 24, Format = "FLAC", HiRes = true, TrackCount = 5 };
        Assert.Equal("24/192", s.AlbumBadge(album));
        Assert.Equal("MP3", s.AlbumBadge(album with { Format = "MP3", MaxBits = null, HiRes = false }));
        Assert.Equal("2021, Chamber, 5 tracks, 27 min", s.AlbumFacts(album));
        Assert.Equal("FLAC, 24/192 kHz, hi-res", s.AlbumFormat(album));
        var track = Track(@"D:\a.flac", rate: 96000, bits: 24);
        Assert.Equal("FLAC 24/96", s.TrackFormat(track));
        Assert.Equal("24/96", s.TrackBadge(track));
        Assert.Equal("MP3", s.TrackBadge(Track(@"D:\b.mp3", bits: null, format: "MP3")));
        Assert.Equal("13", s.DrFigure(new Dynamics { Dr = 12.6 }));
        Assert.Equal("", s.DrFigure(null));
        Assert.Equal("DR 9, loudness range 7 LU", s.DynamicsLine(new Dynamics { Dr = 9.2, Lra = 6.8 }));
        Assert.Equal("Unknown artist", s.ArtistLabel(Library.UnknownArtist));
        Assert.Equal("No genre", s.GroupLabel(Library.NoGenre));
        var tree = Sample();
        Assert.Equal("1 folder, 6 tracks", s.FolderFacts(tree.Find(@"D:\Music")!));
        Assert.Equal("2 tracks, 24/192", s.FolderFacts(tree.Find(@"D:\Music\Quartet\Winter")!));
        Assert.Equal("1 track, MP3", s.FolderFacts(tree.Find(@"D:\Music\Quartet\Summer")!));
    }

    [Fact]
    public void ResolutionsInTheLanguagesNumbers()
    {
        // A decimal comma in Russian; Arabic keeps Western digits, as spec sheets do.
        Assert.Equal("16/44,1", Texts.Russian.Resolution(16, 44100));
        Assert.Equal("24/96", Texts.Arabic.Resolution(24, 96000));
    }
}
