using BitSpring.App;
using BitSpring.Core;
using BitSpring.Model;

namespace BitSpring.Tests;

// Getting music in (the command line, a drop, the pickers), the outputs, the errors as the card
// shows them and the system's media keys: over the stand-in, which counts the tracks started, so
// what must stay silent is seen to.

public sealed class StartOptionsTests
{
    [Fact]
    public void TheRealCoreInTheDevelopmentFoldersByDefault()
    {
        var o = StartOptions.Parse([]);
        Assert.Equal(CoreChoice.Real, o.Core);
        Assert.Equal(AppBuild.Development, o.Folders);
        Assert.Empty(o.Paths);
        Assert.Null(o.Snapshot);
        Assert.Null(o.Open);
    }

    [Theory]
    [InlineData("--folders=dev", AppBuild.Development)]
    [InlineData("--folders=website", AppBuild.Website)]
    [InlineData("--folders=store", AppBuild.Store)]
    // (A word it doesn't know leaves the development folders: never the Tauri app's by mistake.)
    [InlineData("--folders=tauri", AppBuild.Development)]
    [InlineData("--folders", AppBuild.Development)]
    public void TheFoldersAsked(string arg, AppBuild folders) =>
        Assert.Equal(folders, StartOptions.Parse([arg]).Folders);

    [Theory]
    [InlineData("--fake", FakeScene.BitPerfect)]
    [InlineData("--fake=processing", FakeScene.Processing)]
    [InlineData("--fake=empty", FakeScene.Empty)]
    [InlineData("--fake=unplugged", FakeScene.Unplugged)]
    [InlineData("--fake=scanning", FakeScene.Scanning)]
    [InlineData("--fake=crash", FakeScene.Crash)]
    public void TheStandInsScenes(string arg, FakeScene scene)
    {
        var o = StartOptions.Parse([arg]);
        Assert.Equal(CoreChoice.Fake, o.Core);
        Assert.Equal(scene, o.Scene);
        Assert.Equal(CoreChoice.Real, StartOptions.Parse([arg, "--core"]).Core);
    }

    [Fact]
    public void ThePanelsAndThePageOpenedForALook()
    {
        Assert.Equal("enhancers", StartOptions.Parse(["--open=enhancers"]).Open);
        var o = StartOptions.Parse(["--fake", "--open=settings", "--scroll=end", "--snapshot-xaml=shot.png"]);
        Assert.Equal("settings", o.Open);
        Assert.True(o.ScrollToEnd);
        Assert.True(o.Background);
        Assert.False(StartOptions.Parse(["--open=settings"]).ScrollToEnd);
        Assert.False(StartOptions.Parse(["--scroll=start"]).ScrollToEnd);
    }

    [Fact]
    public void PathsAreTheArgumentsThatArentOptions()
    {
        string album = Path.Join(Path.GetTempPath(), "Album");
        var o = StartOptions.Parse(["--fake", album, "--open=output", "track.flac", "--snapshot-xaml", "shot.png"]);
        Assert.Equal([album, Path.GetFullPath("track.flac")], o.Paths);
        Assert.Equal("output", o.Open);
        Assert.True(o.SnapshotXaml);
        Assert.Equal(Path.GetFullPath("shot.png"), o.Snapshot);
    }

    [Fact]
    public void TheLibraryAndWhatToOpenInIt()
    {
        var o = StartOptions.Parse(["--section=library", "--view=tracks", "--open=album:Strings in Winter"]);
        Assert.Equal(1, o.Section);
        Assert.Equal(LibView.Tracks, o.View);
        Assert.Equal("Strings in Winter", o.OpenAlbum);
        Assert.Null(StartOptions.Parse(["--open=folders"]).OpenAlbum);
        Assert.Equal(4, StartOptions.Parse(["--section=equalizer"]).Section);
        Assert.Equal(3, StartOptions.Parse(["--section=network"]).Section);
        Assert.Equal(2, StartOptions.Parse(["--section=streaming"]).Section);
        Assert.Equal(2, StartOptions.Parse(["--open=streaming:signin"]).StartSection);
        Assert.Equal(3, StartOptions.Parse(["--open=network"]).StartSection);
        Assert.Equal(4, StartOptions.Parse(["--open=headphones"]).StartSection);
        Assert.Equal("Road trip", StartOptions.Parse(["--open=playlist:Road trip"]).OpenPlaylist);
        Assert.Equal("II. Adagio", StartOptions.Parse(["--open=quality:II. Adagio"]).OpenQuality);
        Assert.Equal(1, StartOptions.Parse(["--open=abx:result"]).StartSection);
        Assert.Equal(0, StartOptions.Parse(["--open=lyrics:none"]).StartSection);
        Assert.Equal(0, StartOptions.Parse(["--open=idle", "--section=library"]).StartSection);
        // Words it doesn't know: the defaults.
        Assert.Equal(0, StartOptions.Parse(["--section=elsewhere"]).Section);
        Assert.Null(StartOptions.Parse(["--view=shelves"]).View);
    }

    [Fact]
    public void OutOfSightWhenAskedAndForEverySnapshot()
    {
        Assert.False(StartOptions.Parse([]).Background);
        Assert.False(StartOptions.Parse(["--fake", @"D:\Music\a.flac"]).Background);
        Assert.True(StartOptions.Parse(["--background"]).Background);
        Assert.True(StartOptions.Parse(["--fake", "--background", "--lang=ar"]).Background);
        // A snapshot is always taken out of sight, whichever kind, wherever the flag stands.
        Assert.True(StartOptions.Parse(["--snapshot", @"C:\shots\a.png"]).Background);
        Assert.True(StartOptions.Parse([@"--snapshot-xaml=C:\shots\a.png", "--fake"]).Background);
        Assert.True(StartOptions.Parse(["--fake", "--snapshot-xaml", @"C:\shots\a.png"]).Background);
    }
}

public sealed class OpeningTests
{
    private const string Folder = @"D:\Music\Ensemble Corvina\Night Pieces";
    private const string Sheet = @"D:\Music\Ensemble Corvina\Live.cue";

    private static PlayerStore StoreOver(FakeBackend core) =>
        new(new PlayerApi(core), new UiSettings(core.UiSettingsValues()), Texts.English, InlineDispatcher.Instance);

    private static async Task<(FakeBackend Core, PlayerStore Store)> Empty()
    {
        var core = new FakeBackend(FakeScene.Empty, new ManualTime());
        core.Expansions[Folder] =
        [
            new ExpandedFile { Path = Folder + @"\01 Nocturne.flac" },
            new ExpandedFile { Path = Folder + @"\02 Serenade.flac" },
        ];
        core.Expansions[Sheet] =
        [
            new ExpandedFile { Path = @"D:\Music\Ensemble Corvina\Live.flac#cue:1", Title = "Overture", Artist = "Ensemble Corvina" },
            new ExpandedFile { Path = @"D:\Music\Ensemble Corvina\Live.flac#cue:2", Title = "Aria", Artist = "Ensemble Corvina" },
        ];
        var store = StoreOver(core);
        await store.LoadAsync();
        return (core, store);
    }

    [Fact]
    public async Task TheFirstStartShowsTheWayIn()
    {
        var (core, s) = await Empty();
        Assert.Null(s.Shown);
        Assert.Empty(s.QueueRows);
        Assert.Equal("Nothing playing", s.Title);
        Assert.False(s.Playing);
        Assert.Equal(0, core.Plays);
    }

    [Fact]
    public async Task ADroppedFolderQueuesItsFilesAndPlaysTheFirst()
    {
        var (core, s) = await Empty();
        await s.AddPathsAsync([Folder]);
        Assert.Equal(["Nocturne", "Serenade"], s.QueueRows.Select(r => r.Title));
        Assert.Equal(1, core.Plays);
        Assert.True(s.Playing);
        Assert.Equal(0, s.Index);
        Assert.Equal("Nocturne", s.Title);

        // While it plays, more goes to the end and waits there.
        await s.AddPathsAsync([Sheet]);
        Assert.Equal(1, core.Plays);
        Assert.Equal(4, s.QueueRows.Count);
        Assert.Equal("Nocturne", s.Title);
    }

    [Fact]
    public async Task ACueSheetsTracksGoByTheSheetsNames()
    {
        var (_, s) = await Empty();
        await s.AddPathsAsync([Sheet]);
        Assert.Equal(["Overture", "Aria"], s.QueueRows.Select(r => r.Title));
    }

    [Fact]
    public async Task NoAudioInWhatWasDroppedIsSaidAndNothingChanges()
    {
        var (core, s) = await Empty();
        await s.AddPathsAsync([@"D:\Documents\letter.txt"]);
        Assert.Equal("err.noAudio", s.Error?.Key);
        Assert.Equal("Error", s.Readout.Lamp);
        Assert.StartsWith("There are no audio files in what you dropped.", s.Readout.Verdict);
        Assert.Empty(s.QueueRows);
        Assert.Equal(0, core.Plays);

        // Music that does come in takes the message away.
        await s.AddPathsAsync([Folder]);
        Assert.Null(s.Error);
    }

    [Fact]
    public async Task TheCommandLinesFilesWaitWithoutASound()
    {
        var (core, s) = await Empty();
        await s.AddPathsAsync([Folder], play: false);
        Assert.Equal(0, core.Plays);
        Assert.False(s.Playing);
        Assert.False((await new PlayerApi(core).StatusAsync()).Active);
        // The first is on show, paused at its start; Play starts it.
        Assert.Equal("Nocturne", s.Shown?.Title);
        Assert.Equal("0:00", s.PositionText);
        Assert.Equal(0, s.Index);
        await s.TogglePauseCommand.ExecuteAsync(null);
        Assert.Equal(1, core.Plays);
        Assert.True(s.Playing);
        Assert.Equal("Nocturne", s.Now?.Title);
    }
}

public sealed class OutputTests
{
    private static async Task<(FakeBackend Core, UiSettings Settings, PlayerStore Store)> Playing()
    {
        var core = new FakeBackend(FakeScene.BitPerfect, new ManualTime());
        var settings = new UiSettings(core.UiSettingsValues());
        var store = new PlayerStore(new PlayerApi(core), settings, Texts.English, InlineDispatcher.Instance);
        store.AdoptQueue(core.SampleQueue, core.StartIndex);
        await store.LoadAsync();
        return (core, settings, store);
    }

    [Fact]
    public async Task NetworkPlayersAreListedOnlyWhenLookedFor()
    {
        var (_, _, s) = await Playing();
        Assert.DoesNotContain(s.Devices, d => d.Network);
        await s.RefreshDevicesAsync(search: true);
        var living = Assert.Single(s.Devices, d => d.Network);
        Assert.Equal("Living Room", living.Name);
        Assert.Equal("WiiM Pro", living.Model);

        // The open panel asks again every few seconds: the same outputs leave its lists as they are.
        var listed = s.Devices;
        await s.RefreshDevicesAsync(search: true);
        Assert.Same(listed, s.Devices);
    }

    [Fact]
    public async Task APickedOutputIsPlayedOnAndKept()
    {
        var (core, settings, s) = await Playing();
        await s.RefreshDevicesAsync(search: true);
        int plays = core.Plays;
        s.PickDevice(FakeBackend.Speakers);
        Assert.Equal(FakeBackend.Speakers, s.Device?.Uid);
        Assert.Equal(FakeBackend.Speakers, settings.String("device", ""));
        // The track goes on there, where it was.
        Assert.Equal(plays + 1, core.Plays);
        Assert.Equal("Speakers (Realtek(R) Audio)", s.OutputName);

        s.PickDevice(FakeBackend.LivingRoom);
        Assert.True(s.Device?.Network);
    }

    [Fact]
    public async Task ExclusiveAccessOffIsKeptAndPlayedThrough()
    {
        var (_, settings, s) = await Playing();
        Assert.True(s.Exclusive);
        s.PickExclusive(false);
        Assert.False(s.Exclusive);
        Assert.False(settings.Bool("exclusive", true));
        Assert.False(s.Now?.Signal.Exclusive);
        Assert.NotEqual(SignalState.BitPerfect, s.SignalState);
    }
}

public sealed class ErrorTests
{
    [Fact]
    public async Task ADacPulledOutIsSaidInTheCard()
    {
        var core = new FakeBackend(FakeScene.Unplugged, new ManualTime());
        var s = new PlayerStore(new PlayerApi(core), new UiSettings(core.UiSettingsValues()), Texts.English, InlineDispatcher.Instance);
        s.AdoptQueue(core.SampleQueue, core.StartIndex);
        await s.LoadAsync();
        Assert.False(s.Playing);
        Assert.Equal(Tone.Alarm, s.Readout.Tone);
        Assert.Equal("Error", s.Readout.Lamp);
        Assert.Contains("the device was disconnected", s.Readout.Verdict, StringComparison.OrdinalIgnoreCase);

        // Play starts the track there again, and the error is past.
        await s.TogglePauseCommand.ExecuteAsync(null);
        Assert.True(s.Playing);
        Assert.Equal("Bit-perfect", s.Readout.Lamp);
    }

    [Fact]
    public void TheWordsOfAnErrorWithoutACause()
    {
        var line = Texts.English.ErrorLine(new UiError("err.noAudio", null, null));
        Assert.StartsWith("There are no audio files", line);
        Assert.DoesNotContain("{", line);
    }
}

public sealed class RemoteTests
{
    private static async Task<(FakeBackend Core, PlayerStore Store)> Playing()
    {
        var core = new FakeBackend(FakeScene.BitPerfect, new ManualTime());
        var s = new PlayerStore(new PlayerApi(core), new UiSettings(core.UiSettingsValues()), Texts.English, InlineDispatcher.Instance);
        s.AdoptQueue(core.SampleQueue, core.StartIndex);
        await s.LoadAsync();
        return (core, s);
    }

    [Fact]
    public async Task TheMediaKeysPlayPauseAndGoBack()
    {
        // (The system's media controls send Play/Pause through the core, and next and previous
        // as these remote commands.)
        var (core, s) = await Playing();
        core.Announce("remote", """{"kind":"toggle"}""");
        Assert.False(s.Playing);
        core.Announce("remote", """{"kind":"toggle"}""");
        Assert.True(s.Playing);

        core.Announce("remote", """{"kind":"next"}""");
        Assert.Equal(1, s.Index);
        // Within its first 3 seconds, previous is the track before.
        core.Announce("remote", """{"kind":"prev"}""");
        Assert.Equal(0, s.Index);
        Assert.Equal("I. Allegro", s.Title);
    }

    [Fact]
    public async Task TheSystemsSeekBarMovesTheTrack()
    {
        var (core, s) = await Playing();
        core.Announce("remote", """{"kind":"seek","secs":200}""");
        Assert.Equal(200, (await new PlayerApi(core).StatusAsync()).Position);
        Assert.Equal("3:20", s.PositionText);
    }
}
