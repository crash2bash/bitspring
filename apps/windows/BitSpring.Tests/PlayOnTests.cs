using System.Text.Json;
using System.Text.Json.Nodes;
using BitSpring.Core;
using BitSpring.Model;

namespace BitSpring.Tests;

// Folders played through (Android's PlayOnTest.kt): what follows a folder in the tree, when the
// queue goes on into it, then the player and the library doing so over the stand-in core.

public sealed class PlayOnTests
{
    private const string M = @"E:\Music";
    private const string Card = @"D:\Music";

    private static LibTrack Track(string path) => new()
    {
        Path = path,
        Title = FolderPlace.Name(path),
        Duration = 100,
        SampleRate = 44100,
        Bits = 16,
        Format = "FLAC",
        Lossless = true,
        AlbumId = "a",
    };

    // Music\
    //   Artist\
    //     1 First\      a.flac b.flac
    //     2 Second\     a.flac
    //       Bonus\      x.flac          (a folder inside an album)
    //     3 Empty\
    //       CD1\        a.flac          (a folder with only folders in it)
    //     notes.flac                    (the artist folder's own file)
    //   Other\          a.flac
    //   loose.flac
    private static readonly FolderTree Tree = FolderTree.Build(
        [
            Track($@"{M}\Artist\1 First\b.flac"),
            Track($@"{M}\Artist\1 First\a.flac"),
            Track($@"{M}\Artist\2 Second\a.flac"),
            Track($@"{M}\Artist\2 Second\Bonus\x.flac"),
            Track($@"{M}\Artist\3 Empty\CD1\a.flac"),
            Track($@"{M}\Artist\notes.flac"),
            Track($@"{M}\Other\a.flac"),
            Track($@"{M}\loose.flac"),
            Track($@"{Card}\Card album\a.flac"),
        ],
        [M, Card],
        TextOrder.English,
        _ => false);

    private static PlayOnNext? Next(string last) => PlayOn.After(Tree, last, FolderSort.Name, TextOrder.English);

    [Fact]
    public void TheNextAlbumBesideFollowsWithItsFilesInOrder()
    {
        var n = Next($@"{M}\Artist\1 First\b.flac")!;
        // The next album's folders first (as "Play all" plays them), so its Bonus before its own files.
        Assert.Equal($@"{M}\Artist\2 Second\Bonus", n.Folder);
        Assert.Equal([$@"{M}\Artist\2 Second\Bonus\x.flac"], n.Paths);
        Assert.Equal($@"{M}\Artist\2 Second", Next($@"{M}\Artist\2 Second\Bonus\x.flac")!.Folder);
    }

    [Fact]
    public void AFolderWithOnlyFoldersInItIsPassedDownTo() =>
        Assert.Equal($@"{M}\Artist\3 Empty\CD1", Next($@"{M}\Artist\2 Second\a.flac")!.Folder);

    [Fact]
    public void AfterTheLastFolderInsideComeTheFilesOfTheOneAbove()
    {
        // 3 Empty has no files of its own: it is passed for the artist folder's.
        var n = Next($@"{M}\Artist\3 Empty\CD1\a.flac")!;
        Assert.Equal($@"{M}\Artist", n.Folder);
        Assert.Equal([$@"{M}\Artist\notes.flac"], n.Paths);
        Assert.Equal($@"{M}\Other", Next($@"{M}\Artist\notes.flac")!.Folder);
        Assert.Equal(M, Next($@"{M}\Other\a.flac")!.Folder);
    }

    [Fact]
    public void ItGoesOnIntoTheNextLibraryFolderAndStopsAfterTheLast()
    {
        // Two library folders both named Music: by path, D:'s first.
        var n = Next($@"{Card}\Card album\a.flac")!;
        Assert.Equal($@"{M}\Artist\1 First", n.Folder);
        // Its files in the order chosen (by name), not as the scan found them.
        Assert.Equal([$@"{M}\Artist\1 First\a.flac", $@"{M}\Artist\1 First\b.flac"], n.Paths);
        Assert.Null(Next($@"{M}\loose.flac"));
        Assert.Null(Next(@"C:\Somewhere\else\a.flac"));
    }

    [Fact]
    public void OnlyAsTheFoldersLastTrackPlaysWithNothingChangedAndNoRepeatOrShuffle()
    {
        string[] q = ["a", "b", "c"];
        Assert.True(PlayOn.Goes(true, 2, q, "c", RepeatMode.Off, false));
        Assert.False(PlayOn.Goes(false, 2, q, "c", RepeatMode.Off, false), "switched off");
        Assert.False(PlayOn.Goes(true, 1, q, "c", RepeatMode.Off, false), "not the last yet");
        Assert.False(PlayOn.Goes(true, 2, q, "b", RepeatMode.Off, false), "added to since");
        Assert.False(PlayOn.Goes(true, 2, q, null, RepeatMode.Off, false), "not from a folder");
        Assert.False(PlayOn.Goes(true, 2, q, "c", RepeatMode.All, false), "repeat all");
        Assert.False(PlayOn.Goes(true, 2, q, "c", RepeatMode.One, false), "repeat one");
        Assert.False(PlayOn.Goes(true, 2, q, "c", RepeatMode.Off, true), "shuffle");
        Assert.False(PlayOn.Goes(true, -1, [], "c", RepeatMode.Off, false), "empty");
    }
}

/// <summary>The player playing folders through, the folder that follows told by the test.</summary>
public sealed class PlayerPlayOnTests
{
    private static readonly PlayedFrom First = new(PlayedFromKind.Folder, @"D:\Music\First");
    private static readonly PlayOnNext Second = new(@"D:\Music\Second", [@"D:\Music\Second\1.flac", @"D:\Music\Second\2.flac"]);

    private sealed class Scene
    {
        public readonly ManualTime Time = new();
        public readonly FakeBackend Core;
        public readonly UiSettings Settings;
        public readonly PlayerStore Store;
        public readonly List<string> AskedAfter = [];

        /// <summary>The stand-in's four tracks, as a folder's.</summary>
        public readonly IReadOnlyList<string> Folder;

        public Func<string, Task<PlayOnNext?>> Answer = last => Task.FromResult<PlayOnNext?>(last.StartsWith(Second.Folder, StringComparison.Ordinal) ? null : Second);

        private Scene(JsonObject? values)
        {
            Core = new FakeBackend(FakeScene.BitPerfect, Time);
            Settings = new UiSettings(values ?? Core.UiSettingsValues());
            Store = new PlayerStore(new PlayerApi(Core), Settings, Texts.English, InlineDispatcher.Instance);
            Folder = Core.SampleQueue;
            Store.AdoptQueue(Folder, Core.StartIndex);
            Store.FolderAfter = last =>
            {
                AskedAfter.Add(last);
                return Answer(last);
            };
        }

        public static async Task<Scene> Loaded(JsonObject? values = null)
        {
            var s = new Scene(values);
            await s.Store.LoadAsync();
            return s;
        }

        public Task PlayFolderAsync(int from) => Store.PlayPathsAsync(Folder, from, First, playOn: true);

        public IEnumerable<string?> Sent => JsonDocument.Parse(Core.Asked.Last(a => a.Command == "set_queue").Args).RootElement.GetProperty("paths").EnumerateArray().Select(p => p.GetString());
    }

    [Fact]
    public async Task TheNextFolderJoinsAsTheLastTrackStarts()
    {
        var s = await Scene.Loaded();
        await s.PlayFolderAsync(2);
        Assert.Empty(s.AskedAfter);
        Assert.Equal(s.Folder[^1], s.Settings.String("folderPlayOnTail", ""));
        Assert.Equal(4, s.Store.Queue.Count);

        // By itself into the last one: the next folder is there at once, the core told of it.
        s.Time.Advance(TimeSpan.FromSeconds(302 + 5));
        await s.Store.RefreshAsync();
        Assert.Equal(3, s.Store.Index);
        Assert.Equal([s.Folder[^1]], s.AskedAfter);
        Assert.Equal([.. s.Folder, .. Second.Paths], s.Store.Queue);
        Assert.Equal(s.Store.Queue, s.Sent);
        Assert.Equal(new PlayedFrom(PlayedFromKind.Folder, Second.Folder), s.Store.PlayedFrom);
        Assert.Equal(Second.Paths[^1], s.Settings.String("folderPlayOnTail", ""));
        Assert.True(s.Store.Playing);

        // One folder at a time: the one after it only as this one's last track starts.
        await s.Store.PlayIndexAsync(4);
        Assert.Single(s.AskedAfter);
        await s.Store.PlayIndexAsync(5);
        Assert.Equal([s.Folder[^1], Second.Paths[^1]], s.AskedAfter);
        // (Nothing follows it: the queue ends there.)
        Assert.Equal(6, s.Store.Queue.Count);
    }

    [Fact]
    public async Task AFolderOfOneTrackGoesOnAtOnce()
    {
        var s = await Scene.Loaded();
        await s.Store.PlayPathsAsync([s.Folder[0]], 0, First, playOn: true);
        Assert.Equal([s.Folder[0], .. Second.Paths], s.Store.Queue);
        Assert.Equal(0, s.Store.Index);
    }

    [Fact]
    public async Task AnythingElseStopsAtItsEnd()
    {
        var s = await Scene.Loaded();
        await s.Store.PlayPathsAsync(s.Folder, 3, First);
        // A folder's queue added to by hand ends where the listener had it end.
        await s.PlayFolderAsync(0);
        await s.Store.EnqueueAsync([@"D:\Music\Other\1.flac"]);
        Assert.Equal("", s.Settings.String("folderPlayOnTail", "x"));
        await s.Store.PlayIndexAsync(4);
        await s.PlayFolderAsync(0);
        await s.Store.AddPathsAsync([@"D:\Music\Other\1.flac"], play: false);
        await s.Store.PlayIndexAsync(4);
        // Shuffled, it isn't a folder in its order.
        await s.Store.PlayShuffledAsync(s.Folder, First);
        await s.Store.PlayIndexAsync(3);
        Assert.Empty(s.AskedAfter);
    }

    [Fact]
    public async Task NotWithRepeatNorShuffleNorSwitchedOff()
    {
        var s = await Scene.Loaded();
        s.Store.SetFolderPlayOn(false);
        Assert.False(s.Settings.Bool("folderPlayOn", true));
        await s.PlayFolderAsync(3);
        Assert.Empty(s.AskedAfter);

        await s.Store.ToggleShuffleAsync();
        s.Store.SetFolderPlayOn(true);
        Assert.True(s.Settings.Bool("folderPlayOn", false));
        Assert.Empty(s.AskedAfter);
        await s.Store.ToggleShuffleAsync();
        // (Straight again, its last track playing: it goes on.)
        Assert.Equal(3, s.Store.Index);
        Assert.Single(s.AskedAfter);
    }

    [Theory]
    [InlineData("all")]
    [InlineData("one")]
    public async Task NotWhileTheQueueOrTheTrackRepeats(string repeat)
    {
        var values = new FakeBackend(FakeScene.BitPerfect, new ManualTime()).UiSettingsValues();
        values["repeat"] = repeat;
        var s = await Scene.Loaded(values);
        Assert.NotEqual(RepeatMode.Off, s.Store.Repeat);
        await s.PlayFolderAsync(3);
        Assert.Empty(s.AskedAfter);
    }

    [Fact]
    public async Task NotDuringABlindTestNorTheChannelCheck()
    {
        var s = await Scene.Loaded();
        s.Store.SetFolderPlayOn(false);
        await s.PlayFolderAsync(3);
        s.Store.HandOver(true);
        s.Store.SetFolderPlayOn(true);
        Assert.Empty(s.AskedAfter);
        s.Store.HandOver(false);
        await s.Store.RefreshAsync();
        Assert.Single(s.AskedAfter);

        s = await Scene.Loaded();
        s.Store.SetFolderPlayOn(false);
        await s.PlayFolderAsync(3);
        await s.Store.ChannelTestAsync();
        Assert.True(s.Store.Testing);
        s.Store.SetFolderPlayOn(true);
        Assert.Empty(s.AskedAfter);
    }

    [Fact]
    public async Task AQueueChangedMeanwhileIsLeftAsItIs()
    {
        var s = await Scene.Loaded();
        var found = new TaskCompletionSource<PlayOnNext?>();
        s.Answer = _ => found.Task;
        await s.PlayFolderAsync(3);
        Assert.Single(s.AskedAfter);
        await s.Store.EnqueueAsync([@"D:\Music\Other\1.flac"]);
        found.SetResult(Second);
        Assert.Equal([.. s.Folder, @"D:\Music\Other\1.flac"], s.Store.Queue);
        Assert.Equal(First, s.Store.PlayedFrom);

        // Another queue started meanwhile, too.
        found = new TaskCompletionSource<PlayOnNext?>();
        await s.PlayFolderAsync(3);
        await s.Store.PlayPathsAsync([s.Folder[1]], 0);
        found.SetResult(Second);
        Assert.Equal([s.Folder[1]], s.Store.Queue);
        Assert.Null(s.Store.PlayedFrom);
    }

    [Fact]
    public async Task AFailedLookLeavesTheQueueToEnd()
    {
        var s = await Scene.Loaded();
        s.Answer = _ => Task.FromException<PlayOnNext?>(new InvalidOperationException("no library"));
        await s.PlayFolderAsync(3);
        Assert.Single(s.AskedAfter);
        Assert.Equal(s.Folder, s.Store.Queue);
        Assert.Null(s.Store.Error);
    }

    [Fact]
    public async Task AQueueKeptAtItsLastTrackGoesOnAtTheNextStart()
    {
        string folder = Path.Join(Path.GetTempPath(), "bitspring-tests", "playon-" + Guid.NewGuid().ToString("N"));
        try
        {
            var core = new FakeBackend(FakeScene.Empty, new ManualTime());
            var files = new ResumeStore(folder, _ => true);
            files.Save(new SavedPlace { Paths = core.SampleQueue, Straight = [0, 1, 2, 3], NextPlace = 4, Index = 3, Position = 10, Duration = 400, SavedAt = 1 });
            await files.FlushAsync();
            var values = core.UiSettingsValues();
            values["folderPlayOnTail"] = core.SampleQueue[^1];
            var store = new PlayerStore(new PlayerApi(core), new UiSettings(values), Texts.English, InlineDispatcher.Instance, files)
            {
                FolderAfter = _ => Task.FromResult<PlayOnNext?>(Second),
            };
            await store.LoadAsync();
            // Waiting there without a sound, the next folder after it.
            Assert.Equal(0, core.Plays);
            Assert.Equal(3, store.Index);
            Assert.Equal([.. core.SampleQueue, .. Second.Paths], store.Queue);
            await store.KeepNowAsync();
        }
        finally
        {
            if (Directory.Exists(folder))
            {
                Directory.Delete(folder, recursive: true);
            }
        }
    }
}

/// <summary>The library telling the player what follows, its page never opened.</summary>
public sealed class LibraryPlayOnTests
{
    private static readonly string Tide = Path.Join(FakeLibrary.Music, "Ada Marlow", "Low Tide (2012)");
    private static readonly string Moons = Path.Join(FakeLibrary.Music, "Ada Marlow", "Paper Moons (2017)");

    [Fact]
    public async Task AFolderPlayedGoesOnIntoTheNextOne()
    {
        var w = await World.Loaded();
        var lib = w.Library;
        lib.View = LibView.Folders;
        lib.OpenFolder(Tide);
        await lib.PlayFolderAsync(lib.Folder!);
        Assert.Equal(3, w.Player.Queue.Count);
        // The section left, the last track starts.
        lib.View = LibView.Albums;
        await w.Player.PlayIndexAsync(2);
        Assert.Equal(8, w.Player.Queue.Count);
        Assert.All(w.Player.Queue.Skip(3), p => Assert.Equal(Moons, Path.GetDirectoryName(p)));
        Assert.Equal(new PlayedFrom(PlayedFromKind.Folder, Moons), w.Player.PlayedFrom);
        Assert.Equal("Lanterns", w.Player.QueueRows[3].Title);

        // A file picked in the folder: the folder from there, then the next.
        lib.View = LibView.Folders;
        await lib.PlayInFolderAsync(lib.FolderTracks, 2);
        Assert.Equal(8, w.Player.Queue.Count);
    }

    [Fact]
    public async Task ASearchesResultsStopAtTheirEnd()
    {
        var w = await World.Loaded();
        var lib = w.Library;
        lib.View = LibView.Folders;
        lib.OpenFolder(null);
        lib.Query = "glasshouse";
        Assert.True(lib.FolderSearching);
        int found = lib.FolderTracks.Count;
        await lib.PlayInFolderAsync(lib.FolderTracks, found - 1);
        Assert.Equal(found, w.Player.Queue.Count);
        // Nor does an album of the Albums section go on.
        lib.Query = "";
        lib.View = LibView.Albums;
        await lib.PlayAlbumAsync(lib.Shelf.Single(a => a.Title == "Low Tide"), 2);
        Assert.Equal(3, w.Player.Queue.Count);
    }

    [Fact]
    public async Task TheFavouritesAreWaitedFor()
    {
        // Only they are shown, and the queue comes back before the marks are fetched.
        var core = new FakeBackend(FakeScene.BitPerfect, new ManualTime());
        var settings = new UiSettings(core.UiSettingsValues());
        settings.Put("lib.favOnly", true);
        var api = new PlayerApi(core);
        string last = Path.Join(Tide, "03 Breakwater.flac");
        await api.MarkFavoriteAsync(last, true);
        foreach (string next in Directory(core, Moons))
        {
            await api.MarkFavoriteAsync(next, true);
        }
        var player = new PlayerStore(api, settings, Texts.English, InlineDispatcher.Instance);
        var lib = new LibraryStore(api, player, settings, InlineDispatcher.Instance)
        {
            Background = work =>
            {
                work();
                return Task.CompletedTask;
            },
        };
        await lib.LoadAsync();
        var asked = player.FolderAfter!(last);
        // (Not awaited while it isn't done, as below.)
        Assert.True(asked.IsCompleted);
        Assert.Equal(Moons, (await asked)?.Folder);

        static IEnumerable<string> Directory(FakeBackend core, string folder) =>
            core.Library.Tracks.Select(t => t.Path).Where(p => Path.GetDirectoryName(p) == folder);
    }

    [Fact]
    public async Task AskedBeforeTheLibraryIsReadItWaitsForIt()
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
        var asked = player.FolderAfter!(Path.Join(Tide, "03 Breakwater.flac"));
        Assert.False(asked.IsCompleted);
        await lib.LoadAsync();
        // (Not awaited while it isn't done: a library read empty would leave the test waiting.)
        Assert.True(asked.IsCompleted);
        Assert.Equal(Moons, (await asked)?.Folder);
    }
}
