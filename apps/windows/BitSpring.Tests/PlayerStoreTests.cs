using System.Text.Json.Nodes;
using BitSpring.Model;

namespace BitSpring.Tests;

// The player over the stand-in core, as the Now Playing screen and the title bar bind to it. The
// stand-in answers at once and the dispatcher runs inline, so each step is done when its call
// returns; the stand-in's clock moves only when a test moves it.

public sealed class PlayerStoreTests
{
    private sealed class Player
    {
        public readonly ManualTime Time = new();
        public readonly FakeBackend Core;
        public readonly UiSettings Settings;
        public readonly PlayerStore Store;

        public Player(FakeScene scene, JsonObject? settings = null)
        {
            Core = new FakeBackend(scene, Time);
            Settings = new UiSettings(settings ?? Core.UiSettingsValues());
            Store = new PlayerStore(new PlayerApi(Core), Settings, Texts.English, InlineDispatcher.Instance);
            Store.AdoptQueue(Core.SampleQueue, Core.StartIndex);
            Store.RememberDurations(Core.SampleDurations);
        }

        public static async Task<Player> Loaded(FakeScene scene, JsonObject? settings = null)
        {
            var player = new Player(scene, settings);
            await player.Store.LoadAsync();
            return player;
        }
    }

    [Fact]
    public async Task BitPerfectAsTheMockShowsIt()
    {
        var p = await Player.Loaded(FakeScene.BitPerfect);
        var s = p.Store;
        Assert.Equal("I. Allegro", s.Title);
        Assert.Equal("Halvorsen Quartet", s.Artist);
        Assert.Equal("Strings in Winter, 2021", s.AlbumLine);
        Assert.Equal("1:17", s.PositionText);
        Assert.Equal("4:11", s.DurationText);
        Assert.True(s.Playing);
        Assert.Equal(SignalState.BitPerfect, s.SignalState);
        Assert.Equal("Bit-perfect", s.Readout.Lamp);
        Assert.Equal("FiiO Q7, WASAPI exclusive", s.Readout.Place);
        Assert.Equal("FLAC 192/24 → 192/32", s.Readout.Rates);
        // The title bar.
        Assert.Equal("FiiO Q7", s.OutputName);
        Assert.Equal("192 kHz", s.OutputRate);
        Assert.Equal(SignalState.BitPerfect, s.OutputDot);
        Assert.Equal("off", s.EnhancersSummary);
        // The bar at the foot of the other sections.
        Assert.Equal("Bit-perfect, 192 kHz", s.SignalTag);
        // The queue.
        Assert.Equal("4 tracks, 23 min", s.QueueSummary);
        Assert.Equal(["I. Allegro", "II. Adagio", "III. Scherzo", "IV. Finale"], s.QueueRows.Select(r => r.Title));
        Assert.Equal(["1", "2", "3", "4"], s.QueueRows.Select(r => r.Number));
        Assert.Equal("7:18", s.QueueRows[1].Duration);
        Assert.Equal([true, false, false, false], s.QueueRows.Select(r => r.IsCurrent));
        Assert.True(s.HasLyrics);
        Assert.True(s.CanNext);
        Assert.True(s.CanMark);
        Assert.Null(s.Error);
    }

    [Fact]
    public async Task ProcessingAsTheMockShowsIt()
    {
        var p = await Player.Loaded(FakeScene.Processing);
        var s = p.Store;
        Assert.Equal(SignalState.Processed, s.SignalState);
        Assert.Equal("Processing", s.Readout.Lamp);
        Assert.Equal("176.4", s.Readout.Rate);
        Assert.Equal("Processed: 44.1 → 176.4 kHz, linear phase, 64k.", s.Readout.Verdict);
        Assert.Equal("176.4 kHz", s.OutputRate);
        Assert.Equal(SignalState.Processed, s.OutputDot);
        Assert.Equal("upsampling", s.EnhancersSummary);
        Assert.Equal("Processing, 176.4 kHz", s.SignalTag);
        Assert.Equal(192, s.Dsp.UpsampleKhz);
    }

    [Fact]
    public async Task TheAlbumShowsItsCover()
    {
        var p = await Player.Loaded(FakeScene.BitPerfect);
        // The Apple app's demo cover, linked into the output as the model's content.
        Assert.NotNull(FakeBackend.AlbumCover);
        Assert.StartsWith("file:", FakeBackend.AlbumCover);
        Assert.Equal(FakeBackend.AlbumCover, p.Store.Cover);
    }

    [Fact]
    public async Task NextPreviousAndTheRows()
    {
        var s = (await Player.Loaded(FakeScene.BitPerfect)).Store;
        var first = s.QueueRows[0];
        await s.NextCommand.ExecuteAsync(null);
        Assert.Equal("II. Adagio", s.Title);
        Assert.Equal(1, s.Index);
        Assert.Equal("0:00", s.PositionText);
        Assert.Equal([false, true, false, false], s.QueueRows.Select(r => r.IsCurrent));
        // The rows stay the same objects: a list bound to them keeps its place.
        Assert.Same(first, s.QueueRows[0]);
        // (Its tags carry words, untimed: the lyrics' plain state.)
        Assert.True(s.HasLyrics);

        // Within its first 3 seconds, previous goes to the track before.
        await s.PreviousCommand.ExecuteAsync(null);
        Assert.Equal("I. Allegro", s.Title);
        await s.PlayIndexCommand.ExecuteAsync(3);
        Assert.Equal("IV. Finale", s.Title);
        Assert.False(s.CanNext);
        s.CycleRepeatCommand.Execute(null);
        Assert.Equal(RepeatMode.All, s.Repeat);
        Assert.True(s.CanNext);
        await s.NextCommand.ExecuteAsync(null);
        Assert.Equal("I. Allegro", s.Title);
    }

    [Fact]
    public async Task PauseAndPlayOn()
    {
        var s = (await Player.Loaded(FakeScene.BitPerfect)).Store;
        await s.TogglePauseCommand.ExecuteAsync(null);
        Assert.False(s.Playing);
        Assert.True(s.Status.Paused);
        // Paused, the signal is still there: the readout keeps it.
        Assert.Equal(SignalState.BitPerfect, s.SignalState);
        await s.TogglePauseCommand.ExecuteAsync(null);
        Assert.True(s.Playing);
    }

    [Fact]
    public async Task TheQueueGoesOnByItselfAndStopsAtItsEnd()
    {
        var p = await Player.Loaded(FakeScene.BitPerfect);
        var s = p.Store;
        p.Time.Advance(TimeSpan.FromSeconds(251 - 77 + 5));
        await s.RefreshAsync();
        Assert.Equal("II. Adagio", s.Title);
        Assert.Equal(1, s.Index);
        Assert.Equal("0:05", s.PositionText);

        p.Time.Advance(TimeSpan.FromSeconds(438 + 302 + 400));
        await s.RefreshAsync();
        Assert.Equal("IV. Finale", s.Title);
        Assert.False(s.Playing);
        Assert.Equal(SignalState.None, s.SignalState);
        Assert.Equal("No signal", s.Readout.Lamp);
        Assert.Null(s.OutputRate);
        Assert.Equal("", s.SignalTag);
        // With nothing playing, the dot says what the output can do.
        Assert.Equal(SignalState.BitPerfect, s.OutputDot);
    }

    [Fact]
    public async Task ShuffleKeepsThePlayingTrackFirstAndUnshufflesBack()
    {
        var p = await Player.Loaded(FakeScene.BitPerfect);
        var s = p.Store;
        await s.NextCommand.ExecuteAsync(null);
        await s.ToggleShuffleCommand.ExecuteAsync(null);
        Assert.True(s.Shuffle);
        Assert.Equal(0, s.Index);
        Assert.Equal("II. Adagio", s.QueueRows[0].Title);
        Assert.Equal("II. Adagio", s.Title);
        Assert.True(p.Settings.Bool("shuffle", false));
        await s.ToggleShuffleCommand.ExecuteAsync(null);
        Assert.Equal(p.Core.SampleQueue, s.Queue);
        Assert.Equal(1, s.Index);
    }

    [Fact]
    public async Task TheHeart()
    {
        var s = (await Player.Loaded(FakeScene.BitPerfect)).Store;
        Assert.False(s.IsFavorite);
        await s.ToggleFavoriteCommand.ExecuteAsync(null);
        Assert.True(s.IsFavorite);
        Assert.True(s.Marks.IsFavorite(s.Now!.Path));
        await s.ToggleFavoriteCommand.ExecuteAsync(null);
        Assert.False(s.IsFavorite);
    }

    [Fact]
    public async Task AnotherOutputTakesTheTrackOnWithItsOwnProcessing()
    {
        var p = await Player.Loaded(FakeScene.Processing);
        var s = p.Store;
        s.PickDeviceCommand.Execute(FakeBackend.Speakers);
        Assert.Equal("Speakers (Realtek(R) Audio)", s.OutputName);
        Assert.Equal("Speakers (Realtek(R) Audio), WASAPI exclusive", s.Readout.Place);
        // The speakers have no settings of their own: the defaults, which leave a FLAC alone.
        Assert.Equal(SignalState.BitPerfect, s.SignalState);
        Assert.Equal("MP3 and AAC only", s.EnhancersSummary);
        Assert.Equal("I. Allegro", s.Title);
        Assert.Equal("1:17", s.PositionText);
        Assert.Equal(FakeBackend.Speakers, p.Settings.String("device", ""));

        s.PickExclusive(false);
        Assert.Equal("Speakers (Realtek(R) Audio), WASAPI shared", s.Readout.Place);
        Assert.Contains("Windows mixer", s.Readout.Verdict, StringComparison.Ordinal);
        Assert.False(p.Settings.Bool("exclusive", true));
    }

    [Fact]
    public async Task AFirstStartTakesTheDefaultOutput()
    {
        var p = await Player.Loaded(FakeScene.BitPerfect, new JsonObject());
        // (The system's default is the built-in speakers.)
        Assert.Equal(FakeBackend.Speakers, p.Store.Selected);
        Assert.Equal(FakeBackend.Speakers, p.Settings.String("device", ""));
        // No settings kept: the defaults, the lossy corrections on.
        Assert.Equal("MP3 and AAC only", p.Store.EnhancersSummary);
    }

    [Fact]
    public async Task TheRemoteIsCarriedOutLikeTheKeys()
    {
        var p = await Player.Loaded(FakeScene.BitPerfect);
        p.Core.Announce("remote", """{"kind":"next"}""");
        Assert.Equal("II. Adagio", p.Store.Title);
        p.Core.Announce("remote", """{"kind":"repeat","mode":"one"}""");
        Assert.Equal(RepeatMode.One, p.Store.Repeat);
        Assert.Equal("one", p.Settings.String("repeat", ""));
        p.Core.Announce("remote", """{"kind":"pause"}""");
        Assert.False(p.Store.Playing);
        // Something it doesn't read is left alone.
        p.Core.Announce("remote", "[1]");
        Assert.False(p.Store.Playing);
    }

    [Fact]
    public async Task ClearingTheQueueLeavesNothingPlaying()
    {
        var s = (await Player.Loaded(FakeScene.BitPerfect)).Store;
        s.ClearQueueCommand.Execute(null);
        Assert.Equal("Nothing playing", s.Title);
        Assert.Equal("–:––", s.PositionText);
        Assert.Equal("–:––", s.DurationText);
        Assert.Equal("No signal", s.Readout.Lamp);
        Assert.Equal("", s.QueueSummary);
        Assert.Empty(s.QueueRows);
        Assert.False(s.CanMark);
    }

    [Fact]
    public async Task WhatTheScreensBindToFollowsTheTrackGoing()
    {
        // (The screens bind to these plain values, never through a function of Shown: a compiled
        // binding doesn't pass a value gone back to null on to its function.)
        var s = (await Player.Loaded(FakeScene.BitPerfect)).Store;
        Assert.True(s.HasShown);
        Assert.True(s.HasArtist);
        Assert.True(s.HasAlbumLine);
        Assert.True(s.CanPrevNow);
        Assert.True(s.CanSeek);
        Assert.True(s.CanPlayNow);
        Assert.Equal("", s.IdleHint);
        Assert.Equal("Cover of Strings in Winter", s.CoverLabel);
        Assert.Equal("I. Allegro", s.ShownTitle);
        Assert.NotEqual("", s.ShownPath);
        Assert.True(s.HasOutputRate);
        Assert.False(s.IsNetworkOutput);
        Assert.NotEqual("", s.DeviceUid);
        var said = new List<string?>();
        s.PropertyChanged += (_, e) => said.Add(e.PropertyName);

        s.ClearQueueCommand.Execute(null);
        Assert.Null(s.Shown);
        Assert.False(s.HasShown);
        Assert.False(s.HasArtist);
        Assert.False(s.HasAlbumLine);
        Assert.False(s.CanPrevNow);
        Assert.False(s.CanSeek);
        Assert.False(s.CanPlayNow);
        Assert.Equal("Drop an album onto the window or add files. Each track goes to the DAC unchanged.", s.IdleHint);
        Assert.Equal("", s.CoverLabel);
        Assert.Equal("", s.ShownTitle);
        Assert.Equal("", s.ShownPath);
        foreach (string name in new[] { nameof(PlayerStore.HasShown), nameof(PlayerStore.CanPlayNow), nameof(PlayerStore.IdleHint), nameof(PlayerStore.ShownPath), nameof(PlayerStore.CanPrevNow) })
        {
            Assert.Contains(name, said);
        }
    }

    [Fact]
    public async Task APathThatWontPlayIsShownWithWhy()
    {
        var p = await Player.Loaded(FakeScene.BitPerfect);
        // The stand-in knows no such output: the core's error comes back as the player's.
        p.Store.PickDeviceCommand.Execute("{gone}");
        await p.Store.PlayIndexCommand.ExecuteAsync(1);
        Assert.Equal("err.play", p.Store.Error?.Key);
        Assert.Equal(Tone.Alarm, p.Store.Readout.Tone);
        Assert.StartsWith("Couldn't play “II. Adagio”", p.Store.Readout.Verdict, StringComparison.Ordinal);
    }

    [Fact]
    public async Task ASwitchOfLanguageRewordsEverything()
    {
        var s = (await Player.Loaded(FakeScene.BitPerfect)).Store;
        var changed = new List<string?>();
        s.PropertyChanged += (_, e) => changed.Add(e.PropertyName);
        s.Strings = Texts.Russian;
        Assert.Equal("4 трека, 23 мин", s.QueueSummary);
        Assert.Contains(nameof(PlayerStore.Readout), changed);
        Assert.Contains(nameof(PlayerStore.QueueSummary), changed);
        Assert.Equal("I. Allegro", s.Title);
    }

    [Fact]
    public async Task OnlyChangesAreAnnounced()
    {
        var s = (await Player.Loaded(FakeScene.BitPerfect)).Store;
        var changed = new List<string?>();
        s.PropertyChanged += (_, e) => changed.Add(e.PropertyName);
        // The same state polled again (the stand-in's clock stands still): nothing to redraw.
        await s.RefreshAsync();
        Assert.DoesNotContain(nameof(PlayerStore.Title), changed);
        Assert.DoesNotContain(nameof(PlayerStore.PositionText), changed);
    }

    private sealed record SlowStart(FakeBackend Core, SlowCore Slow, PlayerStore Store, ManualTime Time);

    /// <summary>A player whose files are slow to open: each start waits until let go.</summary>
    private static async Task<SlowStart> SlowStarts()
    {
        var time = new ManualTime();
        var core = new FakeBackend(FakeScene.BitPerfect, time);
        var slow = new SlowCore(core);
        var s = new PlayerStore(new PlayerApi(slow), new UiSettings(core.UiSettingsValues()), Texts.English, InlineDispatcher.Instance);
        s.AdoptQueue(core.SampleQueue, core.StartIndex);
        await s.LoadAsync();
        core.Asked.Clear();
        slow.Held.Add("play_file");
        return new SlowStart(core, slow, s, time);
    }

    private static readonly string[] Nas = [@"N:\Music\Far\01 One.flac", @"N:\Music\Far\02 Two.flac"];
    private static readonly string[] Near = [@"C:\Music\Near\01 Uno.flac", @"C:\Music\Near\02 Dos.flac", @"C:\Music\Near\03 Tres.flac"];

    [Fact]
    public async Task ANewTrackShowsNothingOfTheLastOnesCrossfadeOrCut()
    {
        var core = new FakeBackend(FakeScene.BitPerfect, new ManualTime());
        var slow = new SlowCore(core);
        var s = new PlayerStore(new PlayerApi(slow), new UiSettings(core.UiSettingsValues()), Texts.English, InlineDispatcher.Instance);
        s.AdoptQueue(core.SampleQueue, core.StartIndex);
        await s.LoadAsync();
        core.Crossfading = true;
        core.Truncating = true;
        await s.RefreshAsync();
        Assert.True(s.Status.Crossfading);
        Assert.True(s.Status.SourceTruncated);
        Assert.False(s.Status.BitPerfect);
        // Next, and the core slow to say how the new track goes: until it does, the old track's
        // crossfade and cut bits aren't the new one's.
        slow.Held.Add("status");
        await s.NextCommand.ExecuteAsync(null);
        Assert.Equal(1, s.Index);
        Assert.False(s.Status.Crossfading);
        Assert.Null(s.Status.SourceTruncated);
        Assert.Null(s.Status.BitPerfect);
        Assert.NotEqual("Crossfade", s.Readout.Lamp);
    }

    [Fact]
    public async Task AnOlderStartAnsweredLateDoesNotMixTheQueues()
    {
        // An album on a slow disk asked for, then another before the first has opened.
        var (core, slow, s, _) = await SlowStarts();
        var first = s.PlayPathsAsync(Nas, 0);
        Assert.True(s.Loading);
        var second = s.PlayPathsAsync(Near, 1);
        // Both go to the core at once: the slow disk keeps nothing waiting.
        Assert.Equal(2, slow.Waiting);
        // The second opens first and plays.
        await slow.ReleaseAsync(1);
        await second;
        Assert.False(s.Loading);
        Assert.Equal(Near, s.Queue);
        Assert.Equal(1, s.Index);
        Assert.Equal(Near[1], s.Now?.Path);
        // The first, open at last, doesn't begin over it, and says nothing.
        int plays = core.Plays;
        await slow.ReleaseAsync();
        await first;
        Assert.Equal(plays, core.Plays);
        Assert.False(s.Loading);
        Assert.Null(s.Error);
        Assert.Equal(Near, s.Queue);
        Assert.Equal(1, s.Index);
        Assert.Equal(Near[1], s.Now?.Path);
        Assert.Equal(Near[1], (await new PlayerApi(core).NowPlayingAsync())?.Path);
        // Next goes on in the second album.
        slow.Held.Clear();
        await s.NextCommand.ExecuteAsync(null);
        Assert.Equal(Near[2], s.Now?.Path);
        Assert.Equal(2, s.Index);
    }

    [Fact]
    public async Task AnOlderStartOpenedFirstGivesWayToTheNewer()
    {
        var (core, slow, s, _) = await SlowStarts();
        var first = s.PlayPathsAsync(Nas, 0);
        var second = s.PlayPathsAsync(Near, 1);
        // The first opens first: the core knows of the second by then, and doesn't begin it.
        await slow.ReleaseAsync();
        await first;
        Assert.Equal(0, core.Plays);
        Assert.True(s.Loading);
        Assert.Null(s.Error);
        Assert.NotEqual(Nas[0], s.Now?.Path);
        await slow.ReleaseAsync();
        await second;
        Assert.Equal(1, core.Plays);
        Assert.False(s.Loading);
        Assert.Equal(Near, s.Queue);
        Assert.Equal(Near[1], s.Now?.Path);
    }

    [Fact]
    public async Task AStartOvertakenByAClearedQueueNeverBegins()
    {
        var (core, slow, s, _) = await SlowStarts();
        var start = s.PlayPathsAsync([Nas[0]], 0);
        s.ClearQueue();
        Assert.False(s.Loading);
        await slow.ReleaseAsync();
        await start;
        Assert.Equal(0, core.Plays);
        Assert.False(s.Loading);
        Assert.Empty(s.Queue);
        Assert.Null(s.Now);
        Assert.False((await new PlayerApi(core).StatusAsync()).Active);
        // Files added afterwards, not to play: still nothing plays.
        await s.AddPathsAsync([Near[0]], play: false);
        Assert.Equal(0, core.Plays);
        Assert.False((await new PlayerApi(core).StatusAsync()).Active);
    }

    [Fact]
    public async Task AChannelCheckOvertakingAStartGivesWayToThatTrack()
    {
        var (core, slow, s, time) = await SlowStarts();
        var start = s.PlayPathsAsync(Near, 1);
        await s.ChannelTestAsync();
        Assert.True(s.Testing);
        Assert.False(s.Loading);
        await slow.ReleaseAsync();
        await start;
        // The track asked for doesn't begin over the check...
        Assert.Equal(0, core.Plays);
        Assert.True(s.Testing);
        Assert.Equal(Near, s.Queue);
        Assert.Equal(1, s.Index);
        // ...and is the one that comes when it ends, from its start.
        slow.Held.Clear();
        time.Advance(TimeSpan.FromSeconds(4));
        s.PollNow();
        Assert.False(s.Testing);
        Assert.Equal(1, core.Plays);
        Assert.Equal(Near[1], s.Now?.Path);
        Assert.Equal(0, (double?)JsonNode.Parse(core.Asked.Last(a => a.Command == "play_file").Args)!["startAt"]);
    }

    /// <summary>What the core was last told the queue is, and which entry plays.</summary>
    private static (string[] Paths, int? Index) Mirrored(FakeBackend core)
    {
        var args = JsonNode.Parse(core.Asked.Last(a => a.Command == "set_queue").Args)!;
        return ([.. args["paths"]!.AsArray().Select(p => (string)p!)], (int?)args["index"]);
    }

    [Fact]
    public async Task RowsAreTakenOutAndMovedWhileTheMusicPlays()
    {
        var p = await Player.Loaded(FakeScene.BitPerfect);
        var s = p.Store;
        await s.PlayIndexAsync(1);
        Assert.Equal([false, true, true, true], s.QueueRows.Select(r => r.CanUp));
        Assert.Equal([true, true, true, false], s.QueueRows.Select(r => r.CanDown));
        p.Core.Asked.Clear();
        s.Remove(0);
        Assert.Equal(["II. Adagio", "III. Scherzo", "IV. Finale"], s.QueueRows.Select(r => r.Title));
        Assert.Equal(["1", "2", "3"], s.QueueRows.Select(r => r.Number));
        Assert.Equal(0, s.Index);
        Assert.Equal(0, Mirrored(p.Core).Index);
        // The one playing one down, and the last one up: it plays on.
        s.Move([0], 2);
        s.Move([2], 1);
        Assert.Equal(["III. Scherzo", "IV. Finale", "II. Adagio"], s.QueueRows.Select(r => r.Title));
        Assert.Equal(2, s.Index);
        Assert.Equal([false, false, true], s.QueueRows.Select(r => r.IsCurrent));
        Assert.Equal([true, true, false], s.QueueRows.Select(r => r.CanDown));
        Assert.True(s.Playing);
        Assert.DoesNotContain(p.Core.Asked, a => a.Command is "stop" or "play_file");
        // Taken out itself, the music stops; the rest of the queue stays.
        s.Remove(2);
        await s.RefreshAsync();
        Assert.False(s.Playing);
        Assert.Null(s.Now);
        Assert.Equal(-1, s.Index);
        Assert.Equal(2, s.QueueRows.Count);
        Assert.Contains(p.Core.Asked, a => a.Command == "stop");
    }

    [Fact]
    public async Task ARowTakenOutWhileATrackOpensLeavesThatTrackWhereItIsNow()
    {
        var (core, slow, s, _) = await SlowStarts();
        var album = core.SampleQueue;
        var start = s.PlayIndexAsync(2);
        Assert.True(s.Loading);
        s.Remove(1);
        await slow.ReleaseAsync();
        await start;
        Assert.Equal(album[2], s.Now?.Path);
        Assert.Equal(1, s.Index);
        // The core, asked for entry 2, knows it is the second now: the last one follows it.
        Assert.Equal([album[0], album[2], album[3]], Mirrored(core).Paths);
        Assert.Equal(1, Mirrored(core).Index);

        // The same moved, and the one that played till then taken out: what opens takes its place.
        start = s.PlayIndexAsync(2);
        s.Move([2], 0);
        s.Remove(2);
        Assert.DoesNotContain(core.Asked, a => a.Command == "stop");
        await slow.ReleaseAsync();
        await start;
        Assert.Equal(album[3], s.Now?.Path);
        Assert.Equal(0, s.Index);
        Assert.Equal([album[3], album[0]], Mirrored(core).Paths);
        Assert.Equal(0, Mirrored(core).Index);
        Assert.True(s.Playing);
    }

    [Fact]
    public async Task ATrackTakenOutWhileItOpensNeverBegins()
    {
        var (core, slow, s, _) = await SlowStarts();
        // (Nothing plays meanwhile.)
        core.Announce("remote", """{"kind":"stop"}""");
        await s.RefreshAsync();
        Assert.False(s.Status.Active);
        var start = s.PlayIndexAsync(2);
        s.Remove(2);
        Assert.False(s.Loading);
        await slow.ReleaseAsync();
        await start;
        Assert.Equal(0, core.Plays);
        await s.RefreshAsync();
        Assert.False(s.Playing);
        Assert.Null(s.Error);
        Assert.Equal(3, s.QueueRows.Count);
        Assert.Equal(-1, s.Index);
        Assert.False((await new PlayerApi(core).StatusAsync()).Active);
    }

    [Fact]
    public async Task TakenOutWhileItOpensItLeavesWhatPlaysAtItsPlace()
    {
        var (core, slow, s, _) = await SlowStarts();
        string plays = s.Now!.Path;
        await s.SeekAsync(100);
        var start = s.PlayIndexAsync(2);
        s.Remove(2);
        // The one taken out, open at last, doesn't begin.
        await slow.ReleaseAsync();
        await start;
        Assert.Equal(0, core.Plays);
        slow.Held.Clear();
        await slow.ReleaseAsync();
        await s.RefreshAsync();
        Assert.False(s.Loading);
        Assert.True(s.Playing);
        Assert.Null(s.Error);
        Assert.Equal(3, s.QueueRows.Count);
        Assert.Equal(plays, s.Now?.Path);
        Assert.Equal(plays, s.Queue[s.Index]);
        Assert.Equal("1:40", s.PositionText);
    }

    [Fact]
    public async Task ANewQueuesFirstTrackTakenOutWhileItOpensStartsNoOther()
    {
        var (core, slow, s, _) = await SlowStarts();
        var start = s.PlayPathsAsync(Near, 1);
        s.Remove(1);
        slow.Held.Clear();
        while (slow.Waiting > 0)
        {
            await slow.ReleaseAsync();
        }
        await start;
        await s.RefreshAsync();
        Assert.Equal(0, core.Plays);
        Assert.False(s.Playing);
        Assert.Null(s.Error);
        Assert.Equal([Near[0], Near[2]], s.Queue);
        Assert.Equal(-1, s.Index);
    }

    [Fact]
    public async Task WhatPlaysTakenOutStopsWhenTheNextOneDoesNotStart()
    {
        var (core, slow, s, _) = await SlowStarts();
        int playing = s.Index;
        var start = s.PlayIndexAsync(playing + 1);
        s.Remove(playing);
        Assert.True((await new PlayerApi(core).StatusAsync()).Active);
        // The output refuses the next one: what was taken out doesn't play on.
        slow.Held.Clear();
        core.Refuse("play_file");
        await slow.ReleaseAsync();
        await start;
        Assert.Equal("err.play", s.Error?.Key);
        Assert.False((await new PlayerApi(core).StatusAsync()).Active);
        Assert.False(s.Playing);
    }

    [Fact]
    public async Task ShuffledWhileATrackOpensTheRowsKeepTheirPlaces()
    {
        var (core, slow, s, _) = await SlowStarts();
        string opening = s.Queue[2];
        var start = s.PlayIndexAsync(2);
        await s.ToggleShuffleAsync();
        // Another row taken out: the one that opens is still wanted, and begins.
        s.Remove(Enumerable.Range(0, s.Queue.Count).Last(i => s.Queue[i] != opening && i != s.Index));
        slow.Held.Clear();
        await slow.ReleaseAllAsync();
        await start;
        await s.RefreshAsync();
        Assert.Equal(1, core.Plays);
        Assert.Equal(opening, s.Now?.Path);
        Assert.Equal(opening, s.Queue[s.Index]);
    }

    [Fact]
    public async Task TheSleepTimersTimeDuringABlindTestKeepsTheMusicPaused()
    {
        foreach (bool over in new[] { true, false })
        {
            var time = new ManualTime();
            var core = new FakeBackend(FakeScene.BitPerfect, time);
            var s = new PlayerStore(new PlayerApi(core), new UiSettings(core.UiSettingsValues()), Texts.English, InlineDispatcher.Instance) { Clock = time };
            s.AdoptQueue(core.SampleQueue, core.StartIndex);
            await s.LoadAsync();
            await s.SleepInAsync(10);
            await s.RefreshAsync();
            var abx = new AbxStore(new PlayerApi(core), s, InlineDispatcher.Instance) { Polling = false };
            await abx.StartAsync(new AbxRequest(AbxKind.Processing, s.Queue[s.Index], "x"));
            time.Advance(TimeSpan.FromMinutes(over ? 11 : 1));
            await abx.CloseAsync();
            await s.RefreshAsync();
            Assert.True(s.Status.Active);
            Assert.Equal(!over, s.Playing);
        }
    }
}
