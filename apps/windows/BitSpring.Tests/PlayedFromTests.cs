using System.Text.Json.Nodes;
using BitSpring.Model;

namespace BitSpring.Tests;

// Where the queue was started (Android's PlayedFromTest.kt, the Apple app's PlayedFromTests),
// and the Folders section on the stand-in's library: its folder kept, its actions, "go to the
// folder", and the place the cover leads back to, kept across starts.

public sealed class PlayedFromTests
{
    private const string Music = @"D:\Music";

    [Fact]
    public void KeptAndReadBack()
    {
        var f = new PlayedFrom(PlayedFromKind.Folder, $@"{Music}\БИ-2");
        Assert.Equal(f, PlayedFrom.Decode(f.Encoded));
        Assert.Equal($"folder\t{Music}\\БИ-2", f.Encoded);
        Assert.Equal(new PlayedFrom(PlayedFromKind.Tracks), PlayedFrom.Decode(new PlayedFrom(PlayedFromKind.Tracks).Encoded));
        Assert.Null(PlayedFrom.Decode(""));
        Assert.Null(PlayedFrom.Decode(null));
        Assert.Null(PlayedFrom.Decode("radio\tx"));
        // (As Android writes it.)
        Assert.Equal(new PlayedFrom(PlayedFromKind.Playlist, "p1"), PlayedFrom.Decode("playlist\tp1"));
    }

    [Fact]
    public void TheCoverLeadsBackToWhereTheQueueWasStarted()
    {
        var folder = new PlayedFrom(PlayedFromKind.Folder, $@"{Music}\БИ-2");
        Assert.IsType<CoverPlace.Folder>(CoverPlace.Of(folder, $@"{Music}\БИ-2\Аллилуйя\01.flac"));
        // A CUE track: its image's folder.
        Assert.IsType<CoverPlace.Folder>(CoverPlace.Of(folder, $@"{Music}\БИ-2\2000\Image_CD.flac#cue:0-17266"));
        // A track added to the queue from elsewhere: its album.
        Assert.IsType<CoverPlace.Album>(CoverPlace.Of(folder, $@"{Music}\Kaleo\01.flac"));
        Assert.IsType<CoverPlace.Album>(CoverPlace.Of(new PlayedFrom(PlayedFromKind.Folder, $@"{Music}\БИ"), $@"{Music}\БИ-2\01.flac"));
        Assert.IsType<CoverPlace.Tracks>(CoverPlace.Of(new PlayedFrom(PlayedFromKind.Tracks), $@"{Music}\x.flac"));
        Assert.Equal(new CoverPlace.Playlist("p1"), CoverPlace.Of(new PlayedFrom(PlayedFromKind.Playlist, "p1"), $@"{Music}\x.flac"));
        Assert.IsType<CoverPlace.Album>(CoverPlace.Of(new PlayedFrom(PlayedFromKind.Album, "a1"), $@"{Music}\x.flac"));
        // On a share or a media server: the Network section, whatever the queue was started from.
        foreach (string address in new[] { "smb://nas.local/Music/01.flac", "http://192.168.1.5:8200/MediaItems/22.flac" })
        {
            Assert.IsType<CoverPlace.Network>(CoverPlace.Of(null, address));
            Assert.IsType<CoverPlace.Network>(CoverPlace.Of(new PlayedFrom(PlayedFromKind.Playlist, "p1"), address));
        }
        // Started elsewhere (streaming, a file opened): the album.
        Assert.IsType<CoverPlace.Album>(CoverPlace.Of(null, $@"{Music}\x.flac"));
    }
}

public sealed class FoldersSectionTests
{
    private sealed class Scene
    {
        public readonly FakeBackend Core;
        public readonly UiSettings Settings;
        public readonly PlayerApi Api;
        public readonly PlayerStore Player;
        public readonly LibraryStore Library;

        private Scene(JsonObject? values)
        {
            Core = new FakeBackend(FakeScene.BitPerfect, new ManualTime());
            Settings = new UiSettings(values ?? Core.UiSettingsValues());
            Api = new PlayerApi(Core);
            Player = new PlayerStore(Api, Settings, Texts.English, InlineDispatcher.Instance);
            Player.AdoptQueue(Core.SampleQueue, Core.StartIndex);
            Library = NewLibrary(Player);
        }

        public LibraryStore NewLibrary(PlayerStore player) => new(Api, player, Settings, InlineDispatcher.Instance)
        {
            Background = work =>
            {
                work();
                return Task.CompletedTask;
            },
        };

        public static async Task<Scene> Loaded(JsonObject? values = null)
        {
            var s = new Scene(values);
            await s.Player.LoadAsync();
            await s.Library.LoadAsync();
            return s;
        }

        public AlbumItem Album(string title) => Library.Shelf.Single(a => a.Title == title);

        public IReadOnlyList<string> Queue => Player.Queue;
    }

    private static readonly string Winter = Path.GetDirectoryName(FakeLibrary.PlayerAlbum[0])!;

    [Fact]
    public async Task WhereTheQueueWasStartedIsKeptAcrossStarts()
    {
        var s = await Scene.Loaded();
        var lib = s.Library;
        var winter = s.Album("Strings in Winter");
        await lib.PlayAlbumAsync(winter, 1);
        Assert.Equal(new PlayedFrom(PlayedFromKind.Album, winter.Id), s.Player.PlayedFrom);

        lib.View = LibView.Folders;
        lib.OpenFolder(Winter);
        var folder = lib.Folder!;
        await lib.PlayFolderAsync(folder);
        Assert.Equal(new PlayedFrom(PlayedFromKind.Folder, Winter), s.Player.PlayedFrom);
        Assert.Equal($"folder\t{Winter}", s.Settings.String("playedFrom", ""));
        Assert.Equal(FakeLibrary.PlayerAlbum, s.Queue);

        await lib.ShuffleAsync(lib.AllTracksOf(folder), new PlayedFrom(PlayedFromKind.Tracks));
        Assert.Equal("tracks\t", s.Settings.String("playedFrom", ""));
        // The next start reads it back.
        var again = new PlayerStore(s.Api, s.Settings, Texts.English, InlineDispatcher.Instance);
        Assert.Equal(new PlayedFrom(PlayedFromKind.Tracks), again.PlayedFrom);

        // Added to the queue still there: where it was started stays.
        await s.Player.PlayPathsAsync(FakeLibrary.PlayerAlbum, 0, new PlayedFrom(PlayedFromKind.Playlist, "p1"));
        await s.Player.EnqueueAsync([FakeLibrary.PlayerAlbum[0]]);
        Assert.Equal(new PlayedFrom(PlayedFromKind.Playlist, "p1"), s.Player.PlayedFrom);
        // The queue emptied entry by entry: what comes next starts a queue from nowhere.
        while (s.Player.Queue.Count > 0)
        {
            s.Player.Remove(0);
        }
        Assert.Null(s.Player.PlayedFrom);

        // A stale place kept from an earlier start, with no queue now: let go at the first add.
        var stale = new UiSettings(new JsonObject { ["playedFrom"] = "playlist\tp1" });
        var fresh = new PlayerStore(s.Api, stale, Texts.English, InlineDispatcher.Instance);
        Assert.Equal(new PlayedFrom(PlayedFromKind.Playlist, "p1"), fresh.PlayedFrom);
        await fresh.EnqueueAsync([FakeLibrary.PlayerAlbum[2]]);
        Assert.Null(fresh.PlayedFrom);

        // A queue started from elsewhere (the phone remote, streaming) leads to the album.
        await s.Player.PlayPathsAsync(FakeLibrary.PlayerAlbum, 0, new PlayedFrom(PlayedFromKind.Tracks));
        await s.Player.PlayPathsAsync(FakeLibrary.PlayerAlbum, 0);
        Assert.Null(s.Player.PlayedFrom);
        Assert.Equal("", s.Settings.String("playedFrom", "x"));
        // Emptied at once, too.
        await lib.PlayAlbumAsync(winter);
        s.Player.ClearQueue();
        Assert.Null(s.Player.PlayedFrom);
    }

    [Fact]
    public async Task AFilePlayedInAFolderLeadsBackToTheOpenFolder()
    {
        var s = await Scene.Loaded();
        var lib = s.Library;
        lib.View = LibView.Folders;
        lib.OpenFolder(Winter);
        await lib.PlayInFolderAsync(lib.FolderTracks, 2);
        Assert.Equal(FakeLibrary.PlayerAlbum, s.Queue);
        Assert.Equal(2, s.Player.Index);
        Assert.Equal(new PlayedFrom(PlayedFromKind.Folder, Winter), s.Player.PlayedFrom);
        // A search through every library folder: the track's own folder.
        lib.OpenFolder(null);
        lib.Query = "glasshouse";
        Assert.True(lib.FolderSearching);
        var glass = lib.FolderTracks.Single(t => t.Title == "Glasshouse");
        await lib.PlayInFolderAsync(lib.FolderTracks, IndexOf(lib.FolderTracks, glass));
        Assert.Equal(new PlayedFrom(PlayedFromKind.Folder, Path.GetDirectoryName(glass.Path)!), s.Player.PlayedFrom);
        lib.Query = "";
        Assert.False(lib.FolderSearching);
    }

    [Fact]
    public async Task AFoldersActions()
    {
        var s = await Scene.Loaded();
        var lib = s.Library;
        lib.View = LibView.Folders;
        lib.OpenFolder(Path.Join(FakeLibrary.Music, "Ada Marlow"));
        var ada = lib.Folder!;
        // A folder of folders: no one album to open; a folder of files: its album.
        Assert.Null(lib.AlbumOf(ada));
        var moons = lib.FolderRows.Single(r => r.Label == "Paper Moons (2017)");
        Assert.Equal("Paper Moons", lib.AlbumOf(moons.Node)?.Title);
        Assert.NotNull(moons.CoverAlbum);
        Assert.False(moons.Cue);
        // A folder of folders shows the folder sign, not a cover.
        lib.OpenFolder(FakeLibrary.Music);
        Assert.All(lib.FolderRows, r => Assert.Null(r.CoverAlbum));

        // Play all goes through the subfolders in the order shown.
        await lib.PlayFolderAsync(ada);
        Assert.Equal(lib.AllTracksOf(ada).Select(t => t.Path), s.Queue);
        Assert.Equal(11, s.Queue.Count);
        await lib.EnqueueFolderAsync(moons.Node);
        Assert.Equal(16, s.Queue.Count);
        // (Added to the queue: where it was started stays.)
        Assert.Equal(new PlayedFrom(PlayedFromKind.Folder, ada.Path), s.Player.PlayedFrom);
        await lib.ShuffleFolderAsync(moons.Node);
        Assert.True(s.Player.Shuffle);
        Assert.Equal(5, s.Queue.Count);
        Assert.Equal(new PlayedFrom(PlayedFromKind.Folder, moons.Path), s.Player.PlayedFrom);
    }

    [Fact]
    public async Task DontShowThisFolderSkipsItAndStepsOut()
    {
        var s = await Scene.Loaded();
        var lib = s.Library;
        lib.View = LibView.Folders;
        string ada = Path.Join(FakeLibrary.Music, "Ada Marlow");
        string moons = Path.Join(ada, "Paper Moons (2017)");
        lib.OpenFolder(moons);
        Assert.Equal(moons, lib.Folder?.Path);
        await lib.SkipFolderAsync(lib.Folder!.Parent!);
        Assert.Contains(ada, lib.Status!.Skipped);
        await lib.RefreshAsync();
        // Out of it, a level above the folder left out; and it is gone from the list.
        Assert.Equal(FakeLibrary.Music, lib.FolderPath);
        Assert.Equal(FakeLibrary.Music, lib.Folder?.Path);
        Assert.DoesNotContain(lib.FolderRows, r => r.Path == ada);
    }

    [Fact]
    public async Task DontShowAFolderElsewhereLeavesTheOpenOneOpen()
    {
        var s = await Scene.Loaded();
        var lib = s.Library;
        lib.View = LibView.Folders;
        string ada = Path.Join(FakeLibrary.Music, "Ada Marlow");
        string moons = Path.Join(ada, "Paper Moons (2017)");
        string tide = Path.Join(ada, "Low Tide (2012)");
        lib.OpenFolder(moons);
        await lib.SkipFolderAsync(lib.Folder!.Parent!.Folders.Single(f => f.Path == tide));
        Assert.Contains(tide, lib.Status!.Skipped);
        await lib.RefreshAsync();
        // The open folder isn't inside the one left out: it stays open.
        Assert.Equal(moons, lib.FolderPath);
        Assert.Equal(moons, lib.Folder?.Path);
    }

    [Fact]
    public async Task TheFolderOpenIsKeptAcrossStarts()
    {
        var s = await Scene.Loaded();
        s.Library.View = LibView.Folders;
        s.Library.OpenFolder(Winter);
        Assert.Equal(Winter, s.Settings.String("lib.folder", ""));
        var next = s.NewLibrary(s.Player);
        await next.LoadAsync();
        Assert.Equal(Winter, next.FolderPath);
        Assert.Equal(Winter, next.Folder?.Path);
        // A folder gone meanwhile: the nearest one above it.
        s.Library.OpenFolder(null);
        Assert.Equal("", s.Settings.String("lib.folder", "x"));
        var gone = new UiSettings(new JsonObject { ["lib.folder"] = Path.Join(Winter, "Gone"), ["lib.view"] = "folders" });
        var other = new LibraryStore(s.Api, s.Player, gone, InlineDispatcher.Instance) { Background = work => { work(); return Task.CompletedTask; } };
        await other.LoadAsync();
        Assert.Equal(Winter, other.Folder?.Path);
    }

    [Fact]
    public async Task ASnapshotsSettingsAreReadNotWritten()
    {
        // (A development snapshot opens a folder or a section for its picture: the user's next start mustn't.)
        string folder = Path.Join(Path.GetTempPath(), "bitspring-tests", "settings-" + Guid.NewGuid().ToString("N"));
        try
        {
            var kept = UiSettings.InFolder(folder);
            kept.Put("lib.folder", Winter);
            await kept.FlushAsync();
            var look = UiSettings.ReadFromFolder(folder);
            Assert.Equal(Winter, look.String("lib.folder", ""));
            look.Put("lib.folder", FakeLibrary.Music);
            await look.FlushAsync();
            Assert.Equal(FakeLibrary.Music, look.String("lib.folder", ""));
            Assert.Equal(Winter, UiSettings.InFolder(folder).String("lib.folder", ""));
        }
        finally
        {
            Directory.Delete(folder, true);
        }
    }

    [Fact]
    public async Task GoToTheFolderOfWhatPlays()
    {
        var s = await Scene.Loaded();
        var lib = s.Library;
        var winter = s.Album("Strings in Winter");
        lib.Open(winter);
        lib.Query = "x";
        // (The track isn't a favourite: the heart filter would hide it.)
        lib.FavOnly = true;
        lib.Goto(new LibraryGoto(false, FakeLibrary.PlayerAlbum[2], "Halvorsen Quartet", "Strings in Winter") { Folder = true });
        Assert.Equal(LibView.Folders, lib.View);
        Assert.Null(lib.OpenAlbum);
        Assert.Equal("", lib.Query);
        Assert.False(lib.FavOnly);
        Assert.Equal(Winter, lib.Folder?.Path);
        Assert.Contains(lib.FolderTracks, t => t.Path == FakeLibrary.PlayerAlbum[2]);
        // A file the library doesn't know: its album, by name, as "go to the album".
        lib.Goto(new LibraryGoto(false, @"X:\elsewhere\x.flac", "Halvorsen Quartet", "Strings in Winter") { Folder = true });
        Assert.Equal(winter.Id, lib.OpenAlbum?.Id);
    }

    [Fact]
    public async Task TheCurrentRowsMarkFollowsPlayAndPause()
    {
        var s = await Scene.Loaded();
        var lib = s.Library;
        lib.View = LibView.Tracks;
        var current = lib.TrackList.Single(t => t.IsCurrent);
        Assert.Equal(!s.Player.Playing, current.Paused);
        Assert.False(string.IsNullOrEmpty(current.AlbumId));
        bool before = s.Player.Playing;
        await s.Player.TogglePauseAsync();
        Assert.NotEqual(before, s.Player.Playing);
        Assert.Equal(!s.Player.Playing, current.Paused);
        Assert.All(lib.TrackList.Where(t => !t.IsCurrent), t => Assert.False(t.Paused));
    }

    private static int IndexOf(IReadOnlyList<TrackItem> list, TrackItem row)
    {
        for (int i = 0; i < list.Count; i++)
        {
            if (ReferenceEquals(list[i], row))
            {
                return i;
            }
        }
        return -1;
    }
}
