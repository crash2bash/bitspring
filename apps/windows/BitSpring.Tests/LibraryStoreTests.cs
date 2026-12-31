using System.Text.Json;
using BitSpring.Model;

namespace BitSpring.Tests;

// The library over the stand-in core, as the Library section binds to it: the design's ten
// albums, the player playing "Strings in Winter". The stand-in answers at once, the dispatcher
// and the background work run inline, so each step is done when its call returns. Playing is
// checked by the commands the stand-in was sent: it plays nothing.

public sealed class LibraryStoreTests
{
    private static readonly string Winter = FakeLibrary.AlbumId("Halvorsen Quartet", "Strings in Winter");

    private sealed class Scene
    {
        public readonly FakeBackend Core;
        public readonly UiSettings Settings;
        public readonly PlayerStore Player;
        public readonly LibraryStore Library;

        private Scene(FakeScene scene, Strings? strings)
        {
            Core = new FakeBackend(scene, new ManualTime());
            Settings = new UiSettings(Core.UiSettingsValues());
            var api = new PlayerApi(Core);
            Player = new PlayerStore(api, Settings, strings ?? Texts.English, InlineDispatcher.Instance);
            if (scene != FakeScene.Empty)
            {
                Player.AdoptQueue(Core.SampleQueue, Core.StartIndex);
            }
            Library = new LibraryStore(api, Player, Settings, InlineDispatcher.Instance)
            {
                Background = work =>
                {
                    work();
                    return Task.CompletedTask;
                },
            };
        }

        public static async Task<Scene> Loaded(FakeScene scene = FakeScene.BitPerfect, Strings? strings = null)
        {
            var s = new Scene(scene, strings);
            await s.Player.LoadAsync();
            await s.Library.LoadAsync();
            return s;
        }

        public int Count(string command) => Core.Asked.Count(a => a.Command == command);

        public JsonElement Last(string command) => JsonDocument.Parse(Core.Asked.Last(a => a.Command == command).Args).RootElement;

        public AlbumItem Album(string title) => Library.Shelf.Single(a => a.Title == title);
    }

    [Fact]
    public async Task AlbumsAsTheMockShowsThem()
    {
        var s = await Scene.Loaded();
        var lib = s.Library;
        Assert.True(lib.Loaded);
        Assert.False(lib.IsEmpty);
        Assert.Equal(LibView.Albums, lib.View);
        // By artist (the default), each artist's albums by year.
        Assert.Equal(
            ["Low Tide", "Paper Moons", "Paper Moons II", "Glasshouse", "After Hours", "Signal Path", "City Rain", "Strings in Winter", "Surround Sessions", "Quiet Harbour"],
            lib.Shelf.Select(a => a.Title));
        Assert.Equal("10 albums", lib.CountText);
        Assert.Equal("in 2 folders", lib.FoldersText);
        Assert.Null(lib.ScanText);
        Assert.Null(lib.Nothing);
        var winter = s.Album("Strings in Winter");
        Assert.Equal(("Halvorsen Quartet", "2021", "24/192"), (winter.Artist, winter.Year, winter.Badge));
        Assert.Equal("MP3", s.Album("Signal Path").Badge);
        Assert.True(s.Album("Signal Path").Lossy);
        Assert.Equal("16/44.1", s.Album("Quiet Harbour").Badge);
        // The album playing says so; no other.
        Assert.Equal(["Strings in Winter"], lib.Shelf.Where(a => a.IsPlaying).Select(a => a.Title));
    }

    [Fact]
    public async Task OtherOrdersAndFilters()
    {
        var s = await Scene.Loaded();
        var lib = s.Library;
        lib.AlbumSort = AlbumSort.Added;
        Assert.Equal(["Paper Moons", "Signal Path", "Strings in Winter"], lib.Shelf.Take(3).Select(a => a.Title));
        Assert.Equal("added", s.Settings.String("lib.albumSort", ""));
        lib.AlbumSort = AlbumSort.Year;
        Assert.Equal(["Surround Sessions", "Glasshouse", "Strings in Winter"], lib.Shelf.Take(3).Select(a => a.Title));
        lib.HiResOnly = true;
        Assert.Equal(6, lib.Shelf.Count);
        Assert.DoesNotContain(lib.Shelf, a => a.Badge is "MP3" or "16/44.1");
        Assert.Equal("6 albums", lib.CountText);
        Assert.True(s.Settings.Bool("lib.hiResOnly", false));
        lib.HiResOnly = false;
        lib.Query = "ada ";
        Assert.Equal(["Paper Moons II", "Paper Moons", "Low Tide"], lib.Shelf.Select(a => a.Title));
        lib.Query = "nowhere";
        Assert.Empty(lib.Shelf);
        Assert.Equal("Nothing found for “nowhere”.", lib.Nothing);
        Assert.Equal("0 albums", lib.CountText);
    }

    [Fact]
    public async Task TheAlbumPage()
    {
        var s = await Scene.Loaded();
        var lib = s.Library;
        lib.Open(s.Album("Strings in Winter"));
        Assert.Equal("Albums", lib.AlbumCrumb);
        Assert.Equal("2021, Chamber, 5 tracks, 27 min", lib.AlbumFacts);
        Assert.Equal("FLAC, 24/192 kHz, hi-res", lib.AlbumFormat);
        Assert.Equal("DR 13, loudness range 9 LU", lib.AlbumDynamics);
        Assert.Equal(["I. Allegro", "II. Adagio", "III. Scherzo", "IV. Finale", "Encore: Vinterlys"], lib.AlbumTracks.Select(t => t.Title));
        Assert.Equal(["1", "2", "3", "4", "5"], lib.AlbumTracks.Select(t => t.Number));
        Assert.Equal(["13", "12", "13", "12", "13"], lib.AlbumTracks.Select(t => t.Dr));
        Assert.Equal(["4:11", "7:18", "5:02", "6:40", "3:26"], lib.AlbumTracks.Select(t => t.Time));
        Assert.All(lib.AlbumTracks, t => Assert.Equal("24/192", t.Badge));
        // The track playing is the first.
        Assert.Equal([true, false, false, false, false], lib.AlbumTracks.Select(t => t.IsCurrent));
        // Another album's page: no DR measured, the column stays empty.
        lib.Open(s.Album("Glasshouse"));
        Assert.All(lib.AlbumTracks, t => Assert.Equal("", t.Dr));
        Assert.Equal("", lib.AlbumDynamics);
        lib.CloseAlbum();
        Assert.Null(lib.OpenAlbum);
        Assert.Empty(lib.AlbumTracks);
    }

    [Fact]
    public async Task TheTilesSayWhereTheHeartsAre()
    {
        var s = await Scene.Loaded();
        var lib = s.Library;
        Assert.All(lib.Shelf, a => Assert.False(a.HasHeart));
        var winter = s.Album("Strings in Winter");
        await s.Player.Marks.SetFavoriteAsync(FakeLibrary.PlayerAlbum[0], true);
        await s.Player.Marks.SetFavoriteAsync(FakeLibrary.PlayerAlbum[2], true);
        // Two of its tracks: their number, beside an outline.
        Assert.True(winter.HasHeart);
        Assert.False(winter.IsFavorite);
        Assert.Equal(("2", "Favourite tracks: 2"), (winter.FavTracks, winter.HeartTip));
        Assert.Equal(["Strings in Winter"], lib.Shelf.Where(a => a.HasHeart).Select(a => a.Title));
        lib.Open(winter);
        await lib.ToggleAlbumFavoriteAsync();
        Assert.True(winter.IsFavorite);
        Assert.Equal("Favourite album. Favourite tracks: 2", winter.HeartTip);
        // The album alone: the heart, no number.
        await s.Player.Marks.SetFavoriteAsync(FakeLibrary.PlayerAlbum[0], false);
        await s.Player.Marks.SetFavoriteAsync(FakeLibrary.PlayerAlbum[2], false);
        Assert.Equal(("", "Favourite album"), (winter.FavTracks, winter.HeartTip));
        // Tiles made anew (a scan, another language) have them too.
        await lib.RescanAsync();
        Assert.Equal("Favourite album", s.Album("Strings in Winter").HeartTip);
        s.Player.Strings = Texts.Russian;
        Assert.Equal(Texts.Russian.T("fav.album"), s.Album("Strings in Winter").HeartTip);
        await lib.ToggleAlbumFavoriteAsync();
        Assert.False(s.Album("Strings in Winter").HasHeart);
    }

    [Fact]
    public async Task TheAlbumsFolderShownAndLeftOut()
    {
        var s = await Scene.Loaded();
        var lib = s.Library;
        Assert.Equal("", lib.AlbumPlace);
        Assert.False(lib.HasAlbumFolder);
        lib.Open(s.Album("City Rain"));
        string folder = FolderPlace.Parent(lib.AlbumTracks[0].Path);
        Assert.Equal(folder, lib.AlbumPlace);
        Assert.Equal(folder, lib.AlbumFolder?.Path);
        await lib.SkipFolderAsync(lib.AlbumFolder!);
        Assert.Equal(folder, s.Last("library_skip_folder").GetProperty("path").GetString());
        Assert.Null(lib.OpenAlbum);
        Assert.Equal("", lib.AlbumPlace);
        Assert.DoesNotContain(lib.Shelf, a => a.Title == "City Rain");
        // A folder skipped elsewhere leaves the open page alone.
        lib.Open(s.Album("Low Tide"));
        var elsewhere = lib.AlbumFolder!;
        lib.Open(s.Album("Glasshouse"));
        await lib.SkipFolderAsync(elsewhere);
        Assert.Equal("Glasshouse", lib.OpenAlbum?.Title);
    }

    [Fact]
    public async Task PlayingFromTheAlbumPageSendsTheAlbum()
    {
        var s = await Scene.Loaded();
        var lib = s.Library;
        var winter = s.Album("Strings in Winter");
        int plays = s.Core.Plays;
        await lib.PlayAlbumAsync(winter);
        var queue = s.Last("set_queue").GetProperty("paths").EnumerateArray().Select(p => p.GetString()!).ToList();
        Assert.Equal(FakeLibrary.PlayerAlbum, queue);
        Assert.Equal(FakeLibrary.PlayerAlbum[0], s.Last("play_file").GetProperty("path").GetString());
        Assert.Equal(plays + 1, s.Core.Plays);
        // The queue names the encore as its tags do, not as its file does.
        Assert.Equal("Encore: Vinterlys", s.Player.QueueRows[4].Title);
        Assert.Equal("3:26", s.Player.QueueRows[4].Duration);

        // A row of the album: the album plays from it.
        lib.Open(winter);
        await lib.PlayFromAsync(lib.AlbumTracks, 2);
        Assert.Equal(FakeLibrary.PlayerAlbum[2], s.Last("play_file").GetProperty("path").GetString());
        Assert.Equal([false, false, true, false, false], lib.AlbumTracks.Select(t => t.IsCurrent));
    }

    [Fact]
    public async Task ShuffleTurnsShuffleOnAndSendsItFirst()
    {
        var s = await Scene.Loaded();
        var lib = s.Library;
        int asked = s.Core.Asked.Count;
        await lib.ShuffleAlbumAsync(s.Album("Glasshouse"));
        var sent = s.Core.Asked.Skip(asked).Select(a => a.Command).ToList();
        // The play modes before the first track opens.
        Assert.True(sent.IndexOf("set_play_modes") < sent.IndexOf("play_file"));
        Assert.True(s.Last("set_play_modes").GetProperty("shuffle").GetBoolean());
        Assert.True(s.Player.Shuffle);
        var queue = s.Last("set_queue").GetProperty("paths").EnumerateArray().Select(p => p.GetString()!).Order().ToList();
        Assert.Equal(3, queue.Count);
        Assert.All(queue, p => Assert.Contains(@"\Clara Voss\Glasshouse (2022)\", p));
    }

    [Fact]
    public async Task AddToQueueAppends()
    {
        var s = await Scene.Loaded();
        int plays = s.Core.Plays;
        await s.Library.EnqueueAlbumAsync(s.Album("Low Tide"));
        Assert.Equal(7, s.Player.Queue.Count);
        Assert.Equal("Breakwater", s.Player.QueueRows[6].Title);
        // Something plays: the album waits its turn.
        Assert.Equal(plays, s.Core.Plays);
    }

    [Fact]
    public async Task TheAlbumHeart()
    {
        var s = await Scene.Loaded();
        var lib = s.Library;
        lib.Open(s.Album("Strings in Winter"));
        Assert.False(lib.AlbumFavorite);
        await lib.ToggleAlbumFavoriteAsync();
        Assert.True(lib.AlbumFavorite);
        var sent = s.Last("mark_album");
        Assert.Equal(Winter, sent.GetProperty("id").GetString());
        Assert.True(sent.GetProperty("on").GetBoolean());
        // The heart filter: the album shows for its own heart.
        lib.CloseAlbum();
        lib.FavOnly = true;
        Assert.Equal(["Strings in Winter"], lib.Shelf.Select(a => a.Title));
        // And for a heart on a track.
        var harbour = s.Library.Index.Tracks.First(t => t.Album == "Quiet Harbour");
        await s.Player.Marks.SetFavoriteAsync(harbour.Path, true);
        Assert.Equal(["Strings in Winter", "Quiet Harbour"], lib.Shelf.Select(a => a.Title));
    }

    [Fact]
    public async Task ATracksHeartFromTheList()
    {
        var s = await Scene.Loaded();
        var lib = s.Library;
        lib.Open(s.Album("Strings in Winter"));
        var adagio = lib.AlbumTracks[1];
        await lib.ToggleFavoriteAsync(adagio);
        Assert.True(adagio.IsFavorite);
        Assert.Equal(adagio.Path, s.Last("mark_favorite").GetProperty("path").GetString());
        await lib.ToggleFavoriteAsync(adagio);
        Assert.False(adagio.IsFavorite);
    }

    [Fact]
    public async Task ArtistsAndGenres()
    {
        var s = await Scene.Loaded();
        var lib = s.Library;
        lib.View = LibView.Artists;
        Assert.Equal(["All artists", "Ada Marlow", "Clara Voss", "Echo Field", "Fennel", "Halvorsen Quartet", "Nordlys Ensemble"], lib.Groups.Select(g => g.Label));
        Assert.Equal("3 albums", lib.Groups[1].Count);
        Assert.Null(lib.PickedGroup?.Name);
        Assert.Equal(10, lib.Shelf.Count);
        lib.Group = "Halvorsen Quartet";
        Assert.Equal(["Strings in Winter", "Surround Sessions"], lib.Shelf.Select(a => a.Title));
        Assert.Equal("2 albums", lib.CountText);
        lib.View = LibView.Genres;
        Assert.Equal(["All genres", "Ambient", "Chamber", "Classical", "Electronic", "Jazz", "Rock"], lib.Groups.Select(g => g.Label));
        // (An artist picked is no genre: all of them.)
        Assert.Equal(10, lib.Shelf.Count);
        Assert.Equal("genres", s.Settings.String("lib.view", ""));
    }

    [Fact]
    public async Task TheTrackList()
    {
        var s = await Scene.Loaded();
        var lib = s.Library;
        lib.View = LibView.Tracks;
        Assert.Equal(38, lib.TrackList.Count);
        Assert.Equal("38 tracks", lib.CountText);
        // By artist (the default): Ada Marlow's first, her albums by year.
        Assert.Equal("Low Tide", lib.TrackList[0].AlbumTitle);
        Assert.Equal("FLAC 16/44.1", lib.TrackList[0].Format);
        lib.SortTracksBy(TrackSort.Duration);
        Assert.Equal((TrackSort.Duration, false), (lib.TrackSort, lib.TrackAscending));
        Assert.Equal("II. Adagio", lib.TrackList[0].Title);
        Assert.Equal("duration", s.Settings.String("lib.trackSort", ""));
        Assert.False(s.Settings.Bool("lib.trackAsc", true));
        lib.SortTracksBy(TrackSort.Dr);
        // (From the lowest, as TrackTable has it; the unmeasured last.)
        Assert.Equal(["II. Adagio", "IV. Finale", "I. Allegro"], lib.TrackList.Take(3).Select(t => t.Title));
        Assert.Equal("", lib.TrackList[^1].Dr);
        lib.Query = "vinter";
        Assert.Equal(["Encore: Vinterlys"], lib.TrackList.Select(t => t.Title));
        // The list plays from the row picked.
        await lib.PlayFromAsync(lib.TrackList, 0);
        Assert.Equal(FakeLibrary.PlayerAlbum[4], s.Last("play_file").GetProperty("path").GetString());
        Assert.True(lib.TrackList[0].IsCurrent);
    }

    [Fact]
    public async Task TheFoldersSection()
    {
        var s = await Scene.Loaded();
        var lib = s.Library;
        lib.View = LibView.Folders;
        // Two library folders: the list of them, by their whole paths.
        Assert.Null(lib.Folder);
        Assert.Equal([FakeLibrary.HiRes, FakeLibrary.Music], lib.FolderRows.Select(f => f.Label));
        Assert.Equal(["2 folders, 7 tracks", "5 folders, 31 tracks"], lib.FolderRows.Select(f => f.Facts));
        Assert.Equal([false, true], lib.FolderRows.Select(f => f.IsPlaying));
        lib.OpenFolder(FakeLibrary.Music);
        Assert.Equal(FakeLibrary.Music, lib.Folder?.Path);
        Assert.True(lib.CanGoUp);
        Assert.Contains(lib.FolderRows, f => f.Label == "Halvorsen Quartet" && f.IsPlaying);
        lib.OpenFolder(Path.GetDirectoryName(FakeLibrary.PlayerAlbum[0]));
        Assert.Equal("5 tracks, 24/192, 27 min", lib.FolderFacts);
        Assert.Equal(5, lib.FolderTracks.Count);
        Assert.Equal([FakeLibrary.Music, Path.Join(FakeLibrary.Music, "Halvorsen Quartet"), Path.GetDirectoryName(FakeLibrary.PlayerAlbum[0])], lib.FolderChain.Select(f => f.Path));
        Assert.Equal(5, lib.FolderAllTracks().Count);
        lib.FolderUp();
        Assert.Equal(Path.Join(FakeLibrary.Music, "Halvorsen Quartet"), lib.Folder?.Path);
        lib.FolderUp();
        lib.FolderUp();
        Assert.Null(lib.Folder);
        Assert.False(lib.CanGoUp);
        // The search looks everywhere below.
        lib.Query = "glass";
        Assert.Equal(["Glasshouse (2022)"], lib.FolderRows.Select(f => f.Label));
    }

    [Fact]
    public async Task AFoldersTracksInTheOrderChosen()
    {
        var s = await Scene.Loaded();
        var lib = s.Library;
        lib.View = LibView.Folders;
        Assert.Equal(FolderSort.Name, lib.FolderSort);
        lib.OpenFolder(Path.GetDirectoryName(FakeLibrary.PlayerAlbum[0]));
        var byName = lib.FolderTracks.Select(t => t.Title).ToList();
        Assert.Equal(5, byName.Count);

        lib.FolderSort = FolderSort.Title;
        Assert.Equal("title", s.Settings.String("lib.folderSort", ""));
        var titles = lib.FolderTracks.Select(t => t.Title).ToList();
        Assert.Equal(byName.Order(Comparer<string>.Create(TextOrder.English.Compare)), titles);
        // Play all takes them so.
        Assert.Equal(lib.FolderTracks.Select(t => t.Path), lib.FolderAllTracks().Select(t => t.Path));

        lib.FolderSort = FolderSort.Duration;
        var lengths = lib.FolderTracks.Select(t => t.Track.Duration).ToList();
        Assert.Equal(lengths.OrderDescending(), lengths);

        // A folder of folders: each one's own tracks sorted, the folders in their order.
        lib.FolderSort = FolderSort.Title;
        lib.OpenFolder(Path.Join(FakeLibrary.Music, "Ada Marlow"));
        var ada = lib.Folder!;
        var each = ada.Folders.SelectMany(f => f.AllTracks().OrderBy(t => t.Title, Comparer<string>.Create(TextOrder.English.Compare))).Select(t => t.Path);
        Assert.Equal(each, lib.AllTracksOf(ada).Select(t => t.Path));

        // Back to the files by name.
        lib.FolderSort = FolderSort.Name;
        Assert.Equal(ada.AllTracks().Select(t => t.Path), lib.AllTracksOf(ada).Select(t => t.Path));
    }

    [Fact]
    public async Task ShowInFoldersOpensTheAlbumsFolder()
    {
        var s = await Scene.Loaded();
        var lib = s.Library;
        lib.Open(s.Album("Strings in Winter"));
        lib.ShowInFolders();
        Assert.Equal(LibView.Folders, lib.View);
        Assert.Null(lib.OpenAlbum);
        Assert.Equal(Path.GetDirectoryName(FakeLibrary.PlayerAlbum[0]), lib.Folder?.Path);
    }

    [Fact]
    public async Task TheLibraryIsFetchedAgainOnlyWhenItChanged()
    {
        var s = await Scene.Loaded();
        Assert.Equal(1, s.Count("library_albums"));
        Assert.Equal(1, s.Count("library_tracks"));
        await s.Library.RefreshAsync();
        Assert.Equal(1, s.Count("library_albums"));
        // A scan ended (the core's event): the next look sees the new revision.
        s.Core.Change(c => c.Library.Rescan());
        s.Core.Announce("library");
        Assert.Equal(2, s.Count("library_albums"));
        Assert.Equal(2, s.Count("library_tracks"));
        // The tiles are the new library's, the album playing still marked.
        Assert.True(s.Album("Strings in Winter").IsPlaying);
    }

    [Fact]
    public async Task TheFoldersDialog()
    {
        var s = await Scene.Loaded();
        var lib = s.Library;
        Assert.Equal([FakeLibrary.Music, FakeLibrary.HiRes], lib.FolderList.Select(r => r.Path));
        Assert.Equal(["31 tracks", "7 tracks"], lib.FolderList.Select(r => r.Facts));
        Assert.All(lib.FolderList, r => Assert.Empty(r.Except));

        await lib.RemoveFolderAsync(FakeLibrary.HiRes);
        Assert.Equal(FakeLibrary.HiRes, s.Last("library_remove_folder").GetProperty("path").GetString());
        Assert.Equal([FakeLibrary.Music], lib.FolderList.Select(r => r.Path));
        Assert.Equal(8, lib.Shelf.Count);
        Assert.Equal("in 1 folder", lib.FoldersText);

        await lib.AddFoldersAsync([FakeLibrary.HiRes]);
        Assert.Equal(FakeLibrary.HiRes, s.Last("library_add_folder").GetProperty("path").GetString());
        Assert.Equal(10, lib.Shelf.Count);

        // Skip a folder: the walk starts at the library folders.
        await lib.StartSkipAsync();
        Assert.Equal("Skip a folder…", lib.SkipTitle);
        Assert.Equal(["Music", "Hi-Res"], lib.SkipChoices!.Select(c => c.Folder.Name));
        await lib.EnterAsync(lib.SkipChoices![0].Folder);
        Assert.Equal("Music", lib.SkipTitle);
        var echo = lib.SkipChoices!.Single(c => c.Folder.Name == "Echo Field");
        Assert.Equal("7 tracks", echo.Facts);
        await lib.SkipAsync(echo.Folder);
        Assert.Null(lib.SkipChoices);
        Assert.Equal(echo.Folder.Path, s.Last("library_skip_folder").GetProperty("path").GetString());
        Assert.Equal(8, lib.Shelf.Count);
        var row = lib.FolderList[0];
        Assert.Equal([new SkippedFolder(echo.Folder.Path, "except Echo Field")], row.Except);
        Assert.Equal("24 tracks", row.Facts);

        await lib.IncludeFolderAsync(echo.Folder.Path);
        Assert.Equal(echo.Folder.Path, s.Last("library_unskip_folder").GetProperty("path").GetString());
        Assert.Equal(10, lib.Shelf.Count);

        // The walk goes back a level, then ends.
        await lib.StartSkipAsync();
        await lib.EnterAsync(lib.SkipChoices![1].Folder);
        await lib.SkipBackAsync();
        Assert.Equal("Skip a folder…", lib.SkipTitle);
        await lib.SkipBackAsync();
        Assert.Null(lib.SkipChoices);
    }

    [Fact]
    public async Task RescanAsksTheCore()
    {
        var s = await Scene.Loaded();
        await s.Library.RescanAsync();
        Assert.Null(s.Library.FolderError);
        Assert.Equal(1, s.Count("library_rescan"));
    }

    [Fact]
    public async Task WhileScanning()
    {
        var s = await Scene.Loaded(FakeScene.Scanning);
        var lib = s.Library;
        Assert.Equal("Scanning 1,410 of 2,190", lib.ScanText);
        Assert.Equal(1410.0 / 2190, lib.ScanFraction, 6);
        Assert.Equal("3 files couldn't be read: damaged or in an unsupported format.", lib.FailedText);
        Assert.Equal([new SkippedFolder(FakeLibrary.Podcasts, "except Podcasts")], lib.FolderList[0].Except);
    }

    [Fact]
    public async Task AnEmptyLibraryAsksForAFolder()
    {
        var s = await Scene.Loaded(FakeScene.Empty);
        var lib = s.Library;
        Assert.True(lib.IsEmpty);
        Assert.Empty(lib.Shelf);
        Assert.Null(lib.Nothing);
        await lib.AddFoldersAsync([FakeLibrary.Music]);
        Assert.False(lib.IsEmpty);
        Assert.Equal(8, lib.Shelf.Count);
        // Nothing played meanwhile.
        Assert.Equal(0, s.Core.Plays);
    }

    [Fact]
    public async Task GotoBeforeTheAlbumsAreThereWaitsForThem()
    {
        var core = new FakeBackend(FakeScene.BitPerfect, new ManualTime());
        var settings = new UiSettings(core.UiSettingsValues());
        var api = new PlayerApi(core);
        var player = new PlayerStore(api, settings, Texts.English, InlineDispatcher.Instance);
        var lib = new LibraryStore(api, player, settings, InlineDispatcher.Instance)
        {
            Background = work =>
            {
                work();
                return Task.CompletedTask;
            },
        };
        lib.Goto(new LibraryGoto(false, "", null, "Strings in Winter"));
        Assert.Null(lib.OpenAlbum);
        Assert.Equal("", lib.Query);
        await lib.LoadAsync();
        Assert.Equal("Strings in Winter", lib.OpenAlbum?.Title);
        Assert.Equal("", lib.Query);
    }

    [Fact]
    public async Task GotoTheAlbumOrArtistPlaying()
    {
        var s = await Scene.Loaded();
        var lib = s.Library;
        lib.HiResOnly = true;
        lib.Goto(new LibraryGoto(false, FakeLibrary.PlayerAlbum[0], null, null));
        Assert.Equal("Strings in Winter", lib.OpenAlbum?.Title);
        lib.Goto(new LibraryGoto(true, FakeLibrary.PlayerAlbum[0], null, null));
        Assert.Equal(LibView.Artists, lib.View);
        Assert.Equal("Halvorsen Quartet", lib.PickedGroup?.Name);
        lib.Goto(new LibraryGoto(false, @"X:\elsewhere.flac", "Someone", "Unknown Album"));
        Assert.Equal(LibView.Albums, lib.View);
        Assert.Equal("Unknown Album", lib.Query);
        // An album the filter hides: the filter goes.
        lib.Query = "";
        lib.HiResOnly = true;
        lib.Goto(new LibraryGoto(false, s.Library.Index.Tracks.First(t => t.Album == "City Rain").Path, null, null));
        Assert.False(lib.HiResOnly);
        Assert.Equal("City Rain", lib.OpenAlbum?.Title);
    }

    [Fact]
    public async Task CoversComeFromTheCoreOncePerAlbum()
    {
        var s = await Scene.Loaded();
        var winter = s.Album("Strings in Winter");
        string? first = await s.Library.CoverPathAsync(winter.Id, small: true);
        string? again = await s.Library.CoverPathAsync(winter.Id, small: true);
        Assert.Equal(first, again);
        Assert.Equal(1, s.Count("cover_path"));
        Assert.True(s.Last("cover_path").GetProperty("small").GetBoolean());
        Assert.EndsWith("strings-in-winter-design.jpg", first);
    }

    [Fact]
    public async Task AnotherLanguage()
    {
        var s = await Scene.Loaded(strings: Texts.Russian);
        var lib = s.Library;
        Assert.Equal(Texts.Russian.Tn("lib.nAlbums", 10), lib.CountText);
        Assert.Equal("16/44,1", s.Album("Quiet Harbour").Badge);
        s.Player.Strings = Texts.English;
        Assert.Equal("10 albums", lib.CountText);
        Assert.Equal("16/44.1", s.Album("Quiet Harbour").Badge);
    }

    [Fact]
    public async Task TheChoicesAreKept()
    {
        var s = await Scene.Loaded();
        s.Library.View = LibView.Tracks;
        s.Library.FavOnly = true;
        var again = new LibraryStore(new PlayerApi(s.Core), s.Player, s.Settings, InlineDispatcher.Instance);
        Assert.Equal(LibView.Tracks, again.View);
        Assert.True(again.FavOnly);
        Assert.Equal(AlbumSort.Artist, again.AlbumSort);
    }
}
