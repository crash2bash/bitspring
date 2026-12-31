using System.Text.Json.Nodes;
using BitSpring.Model;

namespace BitSpring.Tests;

// Outputs plugged in and pulled out: what takes the sound, what doesn't, and what happens to the
// music (the Apple app's OutputPlugTests.swift asks the same). The stand-in answers at once and
// the dispatcher runs inline, so a change is done when its announcement returns.
public sealed class OutputPlugTests
{
    private static Device Output(string uid, string transport, double rate = 48000, bool isDefault = false) =>
        new() { Uid = uid, Name = uid, Transport = transport, NominalRate = rate, IsDefault = isDefault, Network = transport == "Network" };

    private static readonly Device Speakers = Output("speakers", "BuiltIn", isDefault: true);
    private static readonly Device Jack = Output("jack", "BuiltIn");
    private static readonly Device Dac = Output("dac", "Usb");
    private static readonly Device Wireless = Output("wireless", "Bluetooth");
    private static readonly Device Display = Output("display", "Hdmi");

    private static string? Taken(Device selected, params Device[] arrived) =>
        OutputPlug.Plugged([.. arrived.Select(d => d.Uid)], [selected, .. arrived], selected.Uid)?.Uid;

    [Fact]
    public void DacsAndHeadphonesTakeTheSound()
    {
        Assert.Equal("dac", Taken(Speakers, Dac));
        Assert.Equal("jack", Taken(Speakers, Jack));
        Assert.Equal("wireless", Taken(Speakers, Wireless));
        Assert.Equal("dac", Taken(Wireless, Dac));
        Assert.Equal("dac", Taken(Display, Dac));
        Assert.Equal("other", Taken(Dac, Output("other", "Usb")));
    }

    [Fact]
    public void AWireComesBeforeBluetooth()
    {
        Assert.Null(Taken(Dac, Wireless));
        Assert.Null(Taken(Display, Wireless));
        Assert.Equal("dac", Taken(Speakers, Wireless, Dac));
    }

    [Fact]
    public void DisplaysVirtualDevicesAndVoiceChannelsDoNot()
    {
        Assert.Null(Taken(Speakers, Display));
        Assert.Null(Taken(Speakers, Output("cable", "Virtual")));
        Assert.Null(Taken(Speakers, Output("hands-free", "Bluetooth", rate: 16000)));
    }

    [Fact]
    public void WhatWasSetUpOnPurposeStays()
    {
        Assert.Null(Taken(Output("wiim", "Network", rate: 0), Dac));
        Assert.Null(Taken(Output("cable", "Virtual"), Dac));
    }

    [Fact]
    public void OfADevicesOutputsTheSystemsChoice() =>
        Assert.Equal("phones", Taken(Speakers, Output("line", "Usb"), Output("phones", "Usb", isDefault: true)));

    [Fact]
    public void NotListedYetIsNothing()
    {
        Assert.Null(OutputPlug.Plugged(["dac"], [Speakers], "speakers"));
        Assert.Null(OutputPlug.Plugged([], [Speakers, Dac], "speakers"));
    }

    private static Task<(PlayerStore Store, FakeBackend Core, UiSettings Settings)> Start(string selected, params string[] away) =>
        Start(playOnPlug: false, selected, away);

    private static async Task<(PlayerStore Store, FakeBackend Core, UiSettings Settings)> Start(bool playOnPlug, string selected, params string[] away)
    {
        var core = new FakeBackend(FakeScene.BitPerfect, new ManualTime());
        core.SetOutputsAway(away);
        var settings = new UiSettings(new JsonObject { ["device"] = selected, ["playOnPlug"] = playOnPlug });
        var store = new PlayerStore(new PlayerApi(core), settings, Texts.English, InlineDispatcher.Instance);
        store.AdoptQueue(core.SampleQueue, core.StartIndex);
        store.RememberDurations(core.SampleDurations);
        await store.LoadAsync();
        return (store, core, settings);
    }

    [Fact]
    public async Task TheMusicMovesToADacPluggedIn()
    {
        var (store, core, settings) = await Start(FakeBackend.Speakers, FakeBackend.Q7);
        core.SetOutputsAway([], FakeBackend.Q7);
        Assert.Equal(FakeBackend.Q7, store.Selected);
        Assert.Equal(FakeBackend.Q7, settings.String("device", ""));
        Assert.Equal(1, core.Plays);
        Assert.True(store.Playing);
        Assert.Equal("I. Allegro", store.Title);
        Assert.Equal("1:17", store.PositionText);
    }

    [Fact]
    public async Task PausedItStaysPaused()
    {
        var (store, core, _) = await Start(FakeBackend.Speakers, FakeBackend.Q7);
        core.Announce("remote", """{"kind":"pause"}""");
        core.SetOutputsAway([], FakeBackend.Q7);
        Assert.Equal(FakeBackend.Q7, store.Selected);
        Assert.False(store.Playing);
    }

    [Fact]
    public async Task ADacPulledOutPausesAndIsPickedAgain()
    {
        var (store, core, _) = await Start(FakeBackend.Q7);
        Assert.True(store.Playing);
        core.SetOutputsAway([FakeBackend.Q7]);
        Assert.Equal(FakeBackend.Speakers, store.Selected);
        Assert.False(store.Playing);
        Assert.Equal("1:17", store.PositionText);
        // Back after a moment (no plug): picked again, still paused.
        core.SetOutputsAway([]);
        Assert.Equal(FakeBackend.Q7, store.Selected);
        Assert.False(store.Playing);
    }

    [Fact]
    public async Task AnotherOutputPickedMeanwhileStays()
    {
        var (store, core, _) = await Start(FakeBackend.Q7);
        core.SetOutputsAway([FakeBackend.Q7]);
        store.PickDevice(FakeBackend.Headphones);
        core.SetOutputsAway([]);
        Assert.Equal(FakeBackend.Headphones, store.Selected);
    }

    [Fact]
    public async Task BackAfterAMomentTakesNothingFromTheSpeakers()
    {
        var (store, core, _) = await Start(FakeBackend.Speakers);
        core.SetOutputsAway([FakeBackend.Q7]);
        core.SetOutputsAway([]);
        Assert.Equal(FakeBackend.Speakers, store.Selected);
        Assert.True(store.Playing);
        Assert.Equal(0, core.Plays);
    }

    [Fact]
    public async Task PulledOutDuringABlindTestTheMusicWaitsPaused()
    {
        var (store, core, _) = await Start(FakeBackend.Q7);
        var abx = new AbxStore(new PlayerApi(core), store, InlineDispatcher.Instance) { Polling = false };
        await abx.StartAsync(new AbxRequest(AbxKind.Processing, FakeLibrary.PlayerAlbum[0], "I. Allegro"));
        core.SetOutputsAway([FakeBackend.Q7]);
        Assert.Equal(FakeBackend.Q7, store.Selected);
        Assert.Equal(0, core.Plays);
        await abx.CloseAsync();
        Assert.Equal(FakeBackend.Speakers, store.Selected);
        Assert.False(store.Playing);
    }

    [Fact]
    public async Task WithNoOutputLeftTheOneThatWentStaysPicked()
    {
        var (store, core, settings) = await Start(FakeBackend.Q7, FakeBackend.Speakers, FakeBackend.Headphones);
        core.SetOutputsAway([FakeBackend.Q7, FakeBackend.Speakers, FakeBackend.Headphones]);
        Assert.Equal(FakeBackend.Q7, store.Selected);
        Assert.Equal(FakeBackend.Q7, settings.String("device", ""));
        Assert.False(store.Playing);
        // Another one turns up: the track is taken there.
        core.SetOutputsAway([FakeBackend.Q7, FakeBackend.Headphones], FakeBackend.Speakers);
        Assert.Equal(FakeBackend.Speakers, store.Selected);
        Assert.Equal(1, core.Plays);
        Assert.False(store.Playing);
    }

    [Fact]
    public async Task OfOutputsPluggedInTogetherTheOneLeftBehindIsPickedAgain()
    {
        var (store, core, _) = await Start(FakeBackend.Headphones);
        core.SetOutputsAway([FakeBackend.Q7, FakeBackend.Headphones]);
        Assert.Equal(FakeBackend.Speakers, store.Selected);
        core.SetOutputsAway([], FakeBackend.Q7, FakeBackend.Headphones);
        Assert.Equal(FakeBackend.Headphones, store.Selected);
    }

    [Fact]
    public async Task AnOlderListThatComesLateIsLeftOut()
    {
        var core = new FakeBackend(FakeScene.BitPerfect, new ManualTime());
        core.SetOutputsAway([FakeBackend.Q7]);
        var slow = new SlowCore(core) { DoneWhenAsked = true };
        var store = new PlayerStore(new PlayerApi(slow), new UiSettings(new JsonObject { ["device"] = FakeBackend.Speakers }), Texts.English, InlineDispatcher.Instance);
        store.AdoptQueue(core.SampleQueue, core.StartIndex);
        await store.LoadAsync();
        // The picker's look, answered after the DAC was plugged in and picked.
        slow.Held.Add("list_devices");
        var look = store.RefreshDevicesAsync();
        slow.Held.Clear();
        core.SetOutputsAway([], FakeBackend.Q7);
        Assert.Equal(FakeBackend.Q7, store.Selected);
        await slow.ReleaseAsync();
        await look;
        Assert.Equal(FakeBackend.Q7, store.Selected);
        Assert.True(store.Playing);
    }

    [Fact]
    public async Task ADacThatWontOpenLeavesTheMusicWhereItWas()
    {
        var (store, core, settings) = await Start(FakeBackend.Speakers, FakeBackend.Q7);
        core.WontOpen.Add(FakeBackend.Q7);
        core.SetOutputsAway([], FakeBackend.Q7);
        Assert.Equal(FakeBackend.Speakers, store.Selected);
        Assert.Equal(FakeBackend.Speakers, settings.String("device", ""));
        Assert.True(store.Playing);
        Assert.Null(store.Error);
        Assert.Equal("1:17", store.PositionText);
    }

    [Fact]
    public async Task ADacBackButTakenLeavesTheMusicOnTheStandIn()
    {
        var (store, core, settings) = await Start(FakeBackend.Q7);
        core.SetOutputsAway([FakeBackend.Q7]);
        Assert.Equal(FakeBackend.Speakers, store.Selected);
        await store.TogglePauseAsync();
        Assert.True(store.Playing);
        // Another app took the DAC as it came back.
        core.WontOpen.Add(FakeBackend.Q7);
        core.SetOutputsAway([]);
        Assert.Equal(FakeBackend.Speakers, store.Selected);
        Assert.Equal(FakeBackend.Speakers, settings.String("device", ""));
        Assert.True(store.Playing);
        Assert.Null(store.Error);
    }

    [Fact]
    public void AHeadsetBackInACallWaitsAndAWireKeepsTheMusic()
    {
        Assert.Null(OutputPlug.ComesBack(Output("wireless", "Bluetooth", rate: 16000), Speakers, plays: false));
        Assert.True(OutputPlug.ComesBack(Wireless, Speakers, plays: true));
        Assert.True(OutputPlug.ComesBack(Wireless, Dac, plays: false));
        Assert.False(OutputPlug.ComesBack(Wireless, Dac, plays: true));
        Assert.True(OutputPlug.ComesBack(Dac, Speakers, plays: true));
    }

    [Fact]
    public async Task ABlindTestBegunDuringTheSwitchKeepsThePlayer()
    {
        var core = new FakeBackend(FakeScene.BitPerfect, new ManualTime());
        var slow = new SlowCore(core);
        var store = new PlayerStore(new PlayerApi(slow), new UiSettings(new JsonObject { ["device"] = FakeBackend.Speakers }), Texts.English, InlineDispatcher.Instance);
        store.AdoptQueue(core.SampleQueue, core.StartIndex);
        await store.LoadAsync();
        slow.Held.Add("set_dsp");
        store.PickDevice(FakeBackend.Q7);
        store.HandOver(true);
        await slow.ReleaseAsync();
        Assert.Equal(0, core.Plays);
    }

    [Fact]
    public async Task AListThatCouldntBeReadIsAskedForAgain()
    {
        var (store, core, _) = await Start(FakeBackend.Q7);
        core.Refuse("list_devices");
        core.SetOutputsAway([FakeBackend.Q7]);
        Assert.Equal(FakeBackend.Q7, store.Selected);
        core.Refuse("list_devices", false);
        for (int i = 0; i < 300 && store.Selected != FakeBackend.Speakers; i++)
        {
            await Task.Delay(10, TestContext.Current.CancellationToken);
        }
        Assert.Equal(FakeBackend.Speakers, store.Selected);
        Assert.False(store.Playing);
    }

    // MARK: "Play when headphones are connected"

    [Fact]
    public async Task SwitchedOnPausedMusicPlaysAtTheDacPluggedIn()
    {
        var (store, core, _) = await Start(playOnPlug: true, FakeBackend.Speakers, FakeBackend.Q7);
        core.Announce("remote", """{"kind":"pause"}""");
        Assert.False(store.Playing);
        core.SetOutputsAway([], FakeBackend.Q7);
        Assert.Equal(FakeBackend.Q7, store.Selected);
        Assert.True(store.Playing);
        Assert.Equal("1:17", store.PositionText);
        // Moved there paused, then played on: started once.
        Assert.Equal(1, core.Plays);
    }

    [Fact]
    public async Task ItIsOffUnlessSwitchedOnAndKept()
    {
        var settings = new UiSettings(new JsonObject());
        var api = new PlayerApi(new FakeBackend(FakeScene.Empty, new ManualTime()));
        var store = new PlayerStore(api, settings, Texts.English, InlineDispatcher.Instance);
        Assert.False(store.PlayOnPlug);
        store.SetPlayOnPlug(true);
        Assert.True(settings.Bool("playOnPlug", false));
        Assert.True(new PlayerStore(api, settings, Texts.English, InlineDispatcher.Instance).PlayOnPlug);
        await settings.FlushAsync();
    }

    [Fact]
    public async Task TheOutputLeftBehindBackPlaysOnToo()
    {
        var (store, core, _) = await Start(playOnPlug: true, FakeBackend.Q7);
        core.SetOutputsAway([FakeBackend.Q7]);
        Assert.Equal(FakeBackend.Speakers, store.Selected);
        Assert.False(store.Playing);
        // Plugged in again: picked again, and the music goes on there.
        core.SetOutputsAway([], FakeBackend.Q7);
        Assert.Equal(FakeBackend.Q7, store.Selected);
        Assert.True(store.Playing);
        Assert.Equal("1:17", store.PositionText);
    }

    [Fact]
    public async Task BackAfterAMomentIsNoPlug()
    {
        var (store, core, _) = await Start(playOnPlug: true, FakeBackend.Q7);
        core.SetOutputsAway([FakeBackend.Q7]);
        core.SetOutputsAway([]);
        Assert.Equal(FakeBackend.Q7, store.Selected);
        Assert.False(store.Playing);
    }

    [Fact]
    public async Task TheOnlyOutputBackWhilePickedPlaysOn()
    {
        var (store, core, _) = await Start(playOnPlug: true, FakeBackend.Q7, FakeBackend.Speakers, FakeBackend.Headphones);
        await store.PlayIndexAsync(1);
        // No other output: the one that went stays picked.
        core.SetOutputsAway([FakeBackend.Q7, FakeBackend.Speakers, FakeBackend.Headphones]);
        Assert.Equal(FakeBackend.Q7, store.Selected);
        Assert.False(store.Playing);
        core.SetOutputsAway([FakeBackend.Speakers, FakeBackend.Headphones], FakeBackend.Q7);
        Assert.True(store.Playing);
        Assert.Equal("II. Adagio", store.Title);
    }

    [Fact]
    public async Task AStoppedQueuePlaysItsTrackAndAFinishedOneDoesNot()
    {
        var (store, core, _) = await Start(playOnPlug: true, FakeBackend.Speakers, FakeBackend.Q7);
        core.Announce("remote", """{"kind":"stop"}""");
        Assert.False(store.Status.Active);
        core.SetOutputsAway([], FakeBackend.Q7);
        Assert.True(store.Playing);
        Assert.Equal("I. Allegro", store.Title);

        var time = new ManualTime();
        core = new FakeBackend(FakeScene.BitPerfect, time);
        core.SetOutputsAway([FakeBackend.Q7]);
        store = new PlayerStore(new PlayerApi(core), new UiSettings(new JsonObject { ["device"] = FakeBackend.Speakers, ["playOnPlug"] = true }), Texts.English, InlineDispatcher.Instance);
        store.AdoptQueue(core.SampleQueue, 3);
        await store.LoadAsync();
        time.Advance(TimeSpan.FromHours(1));
        await store.RefreshAsync();
        Assert.True(store.Status.Finished);
        core.SetOutputsAway([], FakeBackend.Q7);
        Assert.Equal(FakeBackend.Q7, store.Selected);
        Assert.False(store.Playing);
        Assert.Equal(0, core.Plays);
    }

    [Fact]
    public async Task WhatWaitsToResumeStartsAtItsPlace()
    {
        var core = new FakeBackend(FakeScene.Empty, new ManualTime());
        core.SetOutputsAway([FakeBackend.Q7]);
        var store = new PlayerStore(new PlayerApi(core), new UiSettings(new JsonObject { ["device"] = FakeBackend.Speakers, ["playOnPlug"] = true }), Texts.English, InlineDispatcher.Instance);
        await store.LoadAsync();
        await store.AddPathsAsync(FakeLibrary.PlayerAlbum, play: false);
        await store.SeekAsync(100);
        Assert.Equal(0, core.Plays);
        core.SetOutputsAway([], FakeBackend.Q7);
        Assert.Equal(1, core.Plays);
        Assert.True(store.Playing);
        Assert.Equal("1:40", store.PositionText);
    }

    [Fact]
    public async Task ADacThatWontOpenOrADisplayStartsNothing()
    {
        var (store, core, _) = await Start(playOnPlug: true, FakeBackend.Speakers, FakeBackend.Q7);
        core.Announce("remote", """{"kind":"pause"}""");
        core.WontOpen.Add(FakeBackend.Q7);
        core.SetOutputsAway([], FakeBackend.Q7);
        // Back on the speakers, still paused: never out loud there.
        Assert.Equal(FakeBackend.Speakers, store.Selected);
        Assert.False(store.Playing);
        Assert.Null(store.Error);

        // Bluetooth headphones don't take the sound from a wire, nor start it there.
        (store, core, _) = await Start(playOnPlug: true, FakeBackend.Q7, FakeBackend.Headphones);
        core.Announce("remote", """{"kind":"pause"}""");
        core.SetOutputsAway([], FakeBackend.Headphones);
        Assert.Equal(FakeBackend.Q7, store.Selected);
        Assert.False(store.Playing);
    }

    [Theory]
    [InlineData("Usb", true)]
    [InlineData("Bluetooth", true)]
    [InlineData("BuiltIn", true)]
    [InlineData("Hdmi", false)]
    [InlineData("Virtual", false)]
    public void OnlyHeadphonesAndDacsStartTheMusic(string transport, bool plays) =>
        Assert.Equal(plays, OutputPlug.PlaysWhenPlugged(Output("x", transport)));

    [Fact]
    public async Task AnOutputThatWontOpenLosesNoPlace()
    {
        var (store, core, _) = await Start(playOnPlug: false, FakeBackend.Speakers);
        await store.SeekAsync(100);
        core.WontOpen.Add(FakeBackend.Q7);
        store.PickDevice(FakeBackend.Q7);
        await store.RefreshAsync();
        Assert.Equal("err.play", store.Error?.Key);
        Assert.False(store.Playing);
        Assert.Equal("1:40", store.PositionText);
        // Free again: Play goes on from there.
        core.WontOpen.Clear();
        await store.TogglePauseAsync();
        Assert.True(store.Playing);
        Assert.Null(store.Error);
        Assert.Equal("1:40", store.PositionText);
    }

    [Fact]
    public async Task PulledOutAgainWhileTheTrackOpensItStaysSilent()
    {
        var core = new FakeBackend(FakeScene.Empty, new ManualTime());
        core.SetOutputsAway([FakeBackend.Q7]);
        var slow = new SlowCore(core);
        var store = new PlayerStore(new PlayerApi(slow), new UiSettings(new JsonObject { ["device"] = FakeBackend.Speakers, ["playOnPlug"] = true }), Texts.English, InlineDispatcher.Instance);
        await store.LoadAsync();
        await store.AddPathsAsync(FakeLibrary.PlayerAlbum, play: false);
        slow.Held.Add("play_file");
        core.SetOutputsAway([], FakeBackend.Q7);
        Assert.True(store.Loading);
        // Gone while the file opened, and the list read by someone else (the output panel).
        slow.Held.Clear();
        core.SetOutputsAway([FakeBackend.Q7]);
        await store.RefreshDevicesAsync();
        await slow.ReleaseAsync();
        for (int i = 0; i < 300 && store.Selected != FakeBackend.Speakers; i++)
        {
            await Task.Delay(10, TestContext.Current.CancellationToken);
        }
        Assert.Equal(FakeBackend.Speakers, store.Selected);
        Assert.False(store.Playing);
        await Task.Delay(200, TestContext.Current.CancellationToken);
        Assert.False(store.Playing);
    }
}
