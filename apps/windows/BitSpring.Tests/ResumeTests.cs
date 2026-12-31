using BitSpring.Model;

namespace BitSpring.Tests;

// Where listening stopped, kept and offered back at the next start without a sound: over the
// stand-in (which counts the tracks started) and a folder of the test's own.

public sealed class ResumeTests : IDisposable
{
    private static readonly IReadOnlyList<string> Album = new FakeBackend(FakeScene.Empty).SampleQueue;

    private readonly string folder = Path.Join(Path.GetTempPath(), "bitspring-tests", "resume-" + Guid.NewGuid().ToString("N"));

    public void Dispose()
    {
        // The store may still be writing the position in the background: a few tries.
        for (int attempt = 0; Directory.Exists(folder); attempt++)
        {
            try
            {
                Directory.Delete(folder, recursive: true);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException && attempt < 20)
            {
                Thread.Sleep(25);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException)
            {
                // (Left in the temporary folder.)
                return;
            }
        }
    }

    private string PlaceFile => Path.Join(folder, ResumeStore.FileName);

    private string PositionFile => Path.Join(folder, ResumeStore.PositionFileName);

    /// <summary>The store's files, as a start finds them; <paramref name="gone"/>: files no longer there.</summary>
    private ResumeStore Files(params string[] gone) => new(folder, p => !gone.Contains(p));

    /// <summary>The app started again: the core has nothing loaded, the place is read back.</summary>
    private async Task<(FakeBackend Core, PlayerStore Store)> Restart(params string[] gone)
    {
        var core = new FakeBackend(FakeScene.Empty, new ManualTime());
        var store = new PlayerStore(new PlayerApi(core), new UiSettings(core.UiSettingsValues()), Texts.English, InlineDispatcher.Instance, Files(gone));
        store.RememberDurations(core.SampleDurations);
        await store.LoadAsync();
        return (core, store);
    }

    /// <summary>A place kept earlier: the album, entry <paramref name="index"/>, <paramref name="position"/> seconds in.</summary>
    private async Task Kept(int index, double position)
    {
        var files = Files();
        files.Save(new SavedPlace
        {
            Paths = Album,
            Straight = [.. Enumerable.Range(0, Album.Count)],
            NextPlace = Album.Count,
            Index = index,
            Position = position,
            Duration = 400,
            SavedAt = 1,
        });
        await files.FlushAsync();
    }

    [Fact]
    public async Task ThePlaceComesBackPausedAndSilent()
    {
        // Listening: the second movement, seeked to 1:40; then the app closes.
        var core = new FakeBackend(FakeScene.BitPerfect, new ManualTime());
        var before = new PlayerStore(new PlayerApi(core), new UiSettings(core.UiSettingsValues()), Texts.English, InlineDispatcher.Instance, Files());
        before.AdoptQueue(core.SampleQueue, core.StartIndex);
        await before.LoadAsync();
        await before.NextCommand.ExecuteAsync(null);
        await before.SeekAsync(100);
        await before.KeepNowAsync();
        Assert.True(File.Exists(PlaceFile));

        var (again, s) = await Restart();
        Assert.Equal(0, again.Plays);
        Assert.False((await new PlayerApi(again).StatusAsync()).Active);
        Assert.False(s.Playing);
        Assert.Null(s.Now);
        Assert.Equal(["I. Allegro", "II. Adagio", "III. Scherzo", "IV. Finale"], s.QueueRows.Select(r => r.Title));
        Assert.Equal(1, s.Index);
        Assert.Equal("II. Adagio", s.Shown?.Title);
        Assert.Equal("II. Adagio", s.Title);
        Assert.Equal("1:40", s.PositionText);
        Assert.Equal("7:18", s.DurationText);
        Assert.True(s.CanMark);
        Assert.Equal("Ready to resume", s.Readout.Lamp);
        Assert.Equal("II. Adagio", s.Readout.Source);

        // Play starts it there.
        await s.TogglePauseCommand.ExecuteAsync(null);
        Assert.Equal(1, again.Plays);
        Assert.True(s.Playing);
        Assert.Equal("Bit-perfect", s.Readout.Lamp);
        Assert.Equal("II. Adagio", s.Now?.Title);
        Assert.Equal(100, (await new PlayerApi(again).StatusAsync()).Position, tolerance: 0.5);
    }

    [Fact]
    public async Task SeekingWhileWaitingMovesOnlyThePlace()
    {
        await Kept(index: 1, position: 100);
        var (core, s) = await Restart();
        await s.SeekCommand.ExecuteAsync(200.0);
        Assert.Equal("3:20", s.PositionText);
        Assert.Equal(0, core.Plays);
        await s.KeepNowAsync();

        // The place moved with it.
        var (_, after) = await Restart();
        Assert.Equal("3:20", after.PositionText);
    }

    [Fact]
    public async Task NextWhileWaitingPlaysTheFollowingTrackFromItsStart()
    {
        await Kept(index: 1, position: 100);
        var (core, s) = await Restart();
        await s.NextCommand.ExecuteAsync(null);
        Assert.Equal(1, core.Plays);
        Assert.Equal(2, s.Index);
        Assert.Equal("III. Scherzo", s.Now?.Title);
        Assert.Equal(0, (await new PlayerApi(core).StatusAsync()).Position);
    }

    [Fact]
    public async Task PreviousWhileWaitingPlaysTheTrackBefore()
    {
        await Kept(index: 1, position: 100);
        var (core, s) = await Restart();
        await s.PreviousCommand.ExecuteAsync(null);
        Assert.Equal(1, core.Plays);
        Assert.Equal("I. Allegro", s.Now?.Title);
    }

    [Fact]
    public async Task PreviousAtTheFirstTrackTakesThePlaceBackToItsStart()
    {
        await Kept(index: 0, position: 100);
        var (core, s) = await Restart();
        await s.PreviousCommand.ExecuteAsync(null);
        Assert.Equal(0, core.Plays);
        Assert.Equal("0:00", s.PositionText);
        Assert.Equal("I. Allegro", s.Shown?.Title);
    }

    [Fact]
    public async Task TheMediaKeysWhileWaiting()
    {
        await Kept(index: 1, position: 100);
        var (core, s) = await Restart();
        core.Announce("remote", """{"kind":"seek","secs":30}""");
        Assert.Equal("0:30", s.PositionText);
        Assert.Equal(0, core.Plays);
        core.Announce("remote", """{"kind":"toggle"}""");
        Assert.Equal(1, core.Plays);
        Assert.True(s.Playing);
        Assert.Equal(30, (await new PlayerApi(core).StatusAsync()).Position);
    }

    [Fact]
    public async Task FilesNoLongerThereAreLeftOutQuietly()
    {
        await Kept(index: 1, position: 100);
        // The waited track is gone: the next one waits in its place, from its start.
        var (core, s) = await Restart(Album[1]);
        Assert.Equal(["I. Allegro", "III. Scherzo", "IV. Finale"], s.QueueRows.Select(r => r.Title));
        Assert.Equal(1, s.Index);
        Assert.Equal("III. Scherzo", s.Shown?.Title);
        Assert.Equal("0:00", s.PositionText);
        Assert.Null(s.Error);
        Assert.Equal(0, core.Plays);
    }

    [Fact]
    public void ATrackInAnArchiveIsThereWhileItsArchiveIs()
    {
        // (Paths of the machine the tests run on: only a whole path of its own is looked for.)
        string At(params string[] parts) => Path.Join([folder, .. parts]);
        string[] files = [At("Album.zip"), At("old.ZIP", "Live.rar"), At("plain.zip", "01.flac")];
        var store = new ResumeStore(folder, files.Contains);
        Assert.True(store.StillThere(At("Album.zip", "CD 1", "01.flac")));
        Assert.True(store.StillThere(At("Album.zip", "image.flac") + "#cue:3-4"));
        // (A folder named as an archive, with an archive inside, and with a plain file inside.)
        Assert.True(store.StillThere(At("old.ZIP", "Live.rar", "01.flac")));
        Assert.True(store.StillThere(At("plain.zip", "01.flac")));
        Assert.False(store.StillThere(At("Gone.zip", "01.flac")));
        Assert.False(store.StillThere(At("plain.zip", "02.flac")));
        Assert.Equal([@"D:\m\old.ZIP", @"D:\m\old.ZIP\Live.rar"], Format.ArchivesOf(@"D:\m\old.ZIP\Live.rar\01.flac#cue:1-2"));
        Assert.Empty(Format.ArchivesOf(@"D:\m\Album.zip"));
    }

    [Fact]
    public async Task NothingLeftIsNothingToResume()
    {
        await Kept(index: 1, position: 100);
        var (_, s) = await Restart([.. Album]);
        Assert.Null(s.Shown);
        Assert.Empty(s.QueueRows);
    }

    [Fact]
    public async Task ClearingTheQueueForgetsThePlace()
    {
        await Kept(index: 1, position: 100);
        var (_, s) = await Restart();
        s.ClearQueue();
        await s.KeepNowAsync();
        Assert.False(File.Exists(PlaceFile));
        Assert.Null(s.Shown);
    }

    [Fact]
    public async Task RemovingTheWaitedTrackWaitsAtTheNext()
    {
        await Kept(index: 1, position: 100);
        var (core, s) = await Restart();
        s.Remove(1);
        Assert.Equal("III. Scherzo", s.Shown?.Title);
        Assert.Equal("0:00", s.PositionText);
        Assert.Equal(0, core.Plays);
    }

    [Fact]
    public async Task AddingWhileWaitingDoesntStartAnything()
    {
        await Kept(index: 1, position: 100);
        var (core, s) = await Restart();
        await s.AddPathsAsync([@"D:\Music\Other\Song.flac"]);
        Assert.Equal(5, s.QueueRows.Count);
        Assert.Equal(0, core.Plays);
        Assert.Equal("II. Adagio", s.Shown?.Title);
        Assert.Equal("1:40", s.PositionText);
    }

    [Fact]
    public async Task ACoreAlreadyPlayingWins()
    {
        await Kept(index: 1, position: 100);
        var core = new FakeBackend(FakeScene.BitPerfect, new ManualTime());
        var s = new PlayerStore(new PlayerApi(core), new UiSettings(core.UiSettingsValues()), Texts.English, InlineDispatcher.Instance, Files());
        await s.LoadAsync();
        Assert.Equal("I. Allegro", s.Now?.Title);
        Assert.True(s.Playing);
        Assert.Equal(0, core.Plays);
    }

    [Fact]
    public async Task ThePositionAloneIsWrittenApart()
    {
        await Kept(index: 1, position: 100);
        var files = Files();
        var place = files.Load()!;
        files.Save(place with { Position = 160, SavedAt = 2 });
        await files.FlushAsync();
        Assert.True(File.Exists(PositionFile));
        Assert.Equal(160, Files().Load()!.Position);

        // Another entry: the place is written whole, and the position file goes.
        files.Save(place with { Index = 2, Position = 5, SavedAt = 3 });
        await files.FlushAsync();
        Assert.False(File.Exists(PositionFile));
        var back = Files().Load()!;
        Assert.Equal((2, 5.0), (back.Index, back.Position));
    }

    [Fact]
    public void APlaceThatDoesntFitIsMendedOrRefused()
    {
        var place = new SavedPlace { Paths = ["a.flac", "b.flac"], Index = 1, Position = 900, Duration = 300, Straight = [0, 0] };
        var mended = place.Checked()!;
        Assert.Equal(300, mended.Position);
        Assert.Equal([0, 1], mended.Straight);
        Assert.Equal(2, mended.NextPlace);
        Assert.Null((place with { Index = 2 }).Checked());
        Assert.Null(new SavedPlace().Checked());
        Assert.Equal(0, (place with { Position = double.NaN }).Checked()!.Position);
    }

    [Fact]
    public void WhatIsKeptOfThePlayersState()
    {
        var q = QueueState.Empty.Replacing(["a", "b", "c"]) with { Index = 1 };
        Assert.Null(ResumeRules.SpotToKeep(QueueState.Empty, null, false, false, 0, 0));
        Assert.Equal(new Spot(1, 42, 300), ResumeRules.SpotToKeep(q, null, loaded: true, ended: false, 42, 300));
        Assert.Equal(new Spot(1, 7, 0), ResumeRules.SpotToKeep(q, new Waiting(7), loaded: false, ended: false, 0, 0));
        // The queue played to its end: its first track from the start.
        Assert.Equal(new Spot(0, 0, 0), ResumeRules.SpotToKeep(q, null, loaded: false, ended: true, 0, 0));
        // Stopped: the entry Play would start, from its start.
        Assert.Equal(new Spot(1, 0, 0), ResumeRules.SpotToKeep(q, null, loaded: false, ended: false, 42, 300));
    }

    [Fact]
    public async Task ClosedDuringTheChannelCheckTheMusicsPlaceIsKept()
    {
        var core = new FakeBackend(FakeScene.BitPerfect, new ManualTime());
        var s = new PlayerStore(new PlayerApi(core), new UiSettings(core.UiSettingsValues()), Texts.English, InlineDispatcher.Instance, Files());
        s.AdoptQueue(core.SampleQueue, core.StartIndex);
        await s.LoadAsync();
        await s.NextCommand.ExecuteAsync(null);
        await s.SeekAsync(100);
        await s.ChannelTestAsync();
        Assert.True(s.Testing);
        await s.KeepNowAsync();

        var (_, after) = await Restart();
        Assert.Equal(1, after.Index);
        Assert.Equal("II. Adagio", after.Shown?.Title);
        Assert.Equal("1:40", after.PositionText);
    }

    [Fact]
    public async Task ClosedDuringABlindTestTheMusicsPlaceIsKept()
    {
        var core = new FakeBackend(FakeScene.BitPerfect, new ManualTime());
        var s = new PlayerStore(new PlayerApi(core), new UiSettings(core.UiSettingsValues()), Texts.English, InlineDispatcher.Instance, Files());
        s.AdoptQueue(core.SampleQueue, core.StartIndex);
        await s.LoadAsync();
        await s.NextCommand.ExecuteAsync(null);
        await s.SeekAsync(100);
        s.HandOver(true);
        // The test's sound moves on in the core: nothing of it is kept.
        await new PlayerApi(core).SeekAsync(5);
        await s.RefreshAsync();
        await s.KeepNowAsync();

        var (_, after) = await Restart();
        Assert.Equal(1, after.Index);
        Assert.Equal("1:40", after.PositionText);
    }
}
