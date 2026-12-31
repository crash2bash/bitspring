using System.Text.Json.Nodes;
using BitSpring.Model;

namespace BitSpring.Tests;

// The Enhancers panel, the output panel's volume, DoP and channel check, and the settings page,
// over the stand-in core: what each pick sends to the core and keeps. Nothing here sounds: the
// stand-in plays nothing.

public sealed class ProcessingTests
{
    private sealed class Player
    {
        public readonly ManualTime Time = new();
        public readonly FakeBackend Core;
        public readonly UiSettings Settings;
        public readonly PlayerStore Store;
        public readonly EnhancersPanel Enhancers;
        public readonly OutputPanel Output;

        private Player(FakeScene scene, JsonObject? settings)
        {
            Core = new FakeBackend(scene, Time);
            Settings = new UiSettings(settings ?? Core.UiSettingsValues());
            Store = new PlayerStore(new PlayerApi(Core), Settings, Texts.English, InlineDispatcher.Instance);
            Store.AdoptQueue(Core.SampleQueue, Core.StartIndex);
            Store.RememberDurations(Core.SampleDurations);
            Enhancers = new EnhancersPanel(Store, InlineDispatcher.Instance);
            Output = new OutputPanel(Store, InlineDispatcher.Instance);
        }

        public static async Task<Player> Loaded(FakeScene scene = FakeScene.BitPerfect, JsonObject? settings = null)
        {
            var player = new Player(scene, settings);
            await player.Store.LoadAsync();
            player.Core.Asked.Clear();
            return player;
        }

        public SettingsStore SettingsPage() =>
            new(Store, new PlayerApi(Core), Settings, Texts.Dictionaries, ["en-US"], "0.27.6");

        public IEnumerable<string> Sent(string command) => Core.Asked.Where(a => a.Command == command).Select(a => a.Args);

        public JsonNode LastSent(string command) => JsonNode.Parse(Sent(command).Last())!;

        public DspSettings Kept(string key) =>
            Settings.Decoded("dspByDevice", ModelJson.Default.DictionaryStringDspEntry)![key].Settings;
    }

    [Fact]
    public async Task ThePanelAsTheMockShowsIt()
    {
        var p = await Player.Loaded(FakeScene.Processing);
        var e = p.Enhancers;
        Assert.Equal("For FiiO Q7", e.Heading);
        Assert.Equal(["Off", "to 192 kHz", "to 384 kHz", "to 768 kHz"], e.UpsampleChoices);
        Assert.Equal(["Off", "192 kHz", "384 kHz", "768 kHz"], e.UpsampleShortChoices);
        Assert.Equal(1, e.UpsampleIndex);
        Assert.Equal("Resamples the track to the highest rate of the same family that the DAC accepts (44.1 → 352.8, 48 → 384).", e.UpsamplingHelp);
        Assert.True(e.ShowsFilter);
        Assert.Equal(["Standard", "Linear phase", "Minimum phase", "Apodizing"], e.Filters.Select(f => f.Label));
        Assert.Equal(1, e.FilterIndex);
        Assert.True(e.HasLength);
        Assert.Equal(["64k", "1M"], e.Lengths);
        Assert.Equal(0, e.LengthIndex);
        Assert.Equal("Processor load: 7% of one core", e.FilterLoad);
        Assert.Null(e.FilterNotice);
        Assert.Equal(["Off", "DSD64", "DSD128", "DSD256"], e.DsdChoices);
        Assert.Equal(0, e.DsdIndex);
        Assert.False(e.DsdOn);
        Assert.Equal(["Off", "Light", "Medium", "Strong"], e.CrossfeedChoices);
        Assert.Equal("Off", e.EqLine);
        Assert.Equal(["Off", "By track", "By album"], e.LevelChoices);
        Assert.True(e.PeakHeadroom);
        Assert.False(e.Headroom);
        Assert.True(e.FooterProcessing);
        Assert.Equal("Bit-perfect is off because of: upsampling. With that off, lossless files go to the DAC untouched again.", e.Footer);
        // No other output has settings yet: nothing to copy from.
        Assert.Empty(e.Others);
    }

    [Fact]
    public async Task APickIsSentAndKeptAsTheOutputsOwn()
    {
        var p = await Player.Loaded();
        await p.Enhancers.PickUpsample(2);
        var sent = p.LastSent("set_dsp");
        Assert.Equal(FakeBackend.Q7, (string?)sent["deviceUid"]);
        Assert.Equal(384, (double?)sent["upsampleKhz"]);
        Assert.Equal(384, p.Kept(FakeBackend.Q7).UpsampleKhz);
        Assert.Equal("upsampling", p.Store.EnhancersSummary);
        Assert.Equal(2, p.Enhancers.UpsampleIndex);
        // The track goes on with the new chain: no play_file, nothing restarted.
        Assert.Equal(0, p.Core.Plays);

        await p.Enhancers.PickFilter(2);
        await p.Enhancers.PickLength(1);
        await p.Enhancers.PickCrossfeed(1);
        await p.Enhancers.PickLevel(2);
        await p.Enhancers.SetRestoreHighs(true);
        var kept = p.Kept(FakeBackend.Q7);
        Assert.Equal(UpsampleFilter.Minimum, kept.UpsampleFilter);
        Assert.Equal(1_048_576, kept.UpsampleTaps);
        Assert.Equal(Crossfeed.Light, kept.Crossfeed);
        Assert.Equal(LevelMode.Album, kept.Level);
        Assert.True(kept.RestoreHighs);
        Assert.Equal("minimum", (string?)p.LastSent("set_dsp")["upsampleFilter"]);

        // The same pick again sends nothing.
        int before = p.Sent("set_dsp").Count();
        await p.Enhancers.PickCrossfeed(1);
        Assert.Equal(before, p.Sent("set_dsp").Count());
    }

    [Fact]
    public async Task DsdOutputShowsItsModulatorAndNotes()
    {
        var p = await Player.Loaded();
        await p.Enhancers.PickDsd(3);
        var e = p.Enhancers;
        Assert.True(e.DsdOn);
        Assert.Equal(256, p.Kept(FakeBackend.Q7).DsdOut);
        Assert.True(e.ShowsFilter);
        Assert.NotNull(e.DsdUpsamplingNote);
        Assert.Equal(["7th order", "5th order"], e.Modulators.Select(m => m.Label));
        Assert.Contains("160 dB", e.Modulators[0].Help, StringComparison.Ordinal);
        Assert.Contains("146 dB", e.Modulators[1].Help, StringComparison.Ordinal);
        Assert.Contains("Needs exclusive mode and DoP switched on for the device.", e.DsdHelp, StringComparison.Ordinal);
        await e.PickModulator(1);
        Assert.Equal(5, p.Kept(FakeBackend.Q7).DsdOrder);
        Assert.Equal(5, (int?)p.LastSent("set_dsp")["dsdOrder"]);
    }

    [Fact]
    public async Task ASmallerDacIsOfferedLess()
    {
        var p = await Player.Loaded();
        p.Store.PickDevice(FakeBackend.Speakers);
        Assert.Equal(["Off", "to 192 kHz"], p.Enhancers.UpsampleChoices);
        Assert.Equal("For Speakers (Realtek(R) Audio)", p.Enhancers.Heading);
    }

    [Fact]
    public async Task CopyFromAnotherOutput()
    {
        var p = await Player.Loaded();
        p.Store.PickDevice(FakeBackend.Speakers);
        await p.Enhancers.PickCrossfeed(2);
        p.Store.PickDevice(FakeBackend.Q7);
        var other = Assert.Single(p.Enhancers.Others);
        Assert.Equal(new DspSource(FakeBackend.Speakers, "Speakers (Realtek(R) Audio)"), other);

        await p.Enhancers.CopyFrom(FakeBackend.Speakers);
        var sent = p.LastSent("set_dsp");
        Assert.Equal(FakeBackend.Q7, (string?)sent["deviceUid"]);
        Assert.Equal("medium", (string?)sent["crossfeed"]);
        Assert.Equal(Crossfeed.Medium, p.Kept(FakeBackend.Q7).Crossfeed);
    }

    [Fact]
    public async Task AFilterStepTheCoreTookIsKeptAndSaid()
    {
        var p = await Player.Loaded(FakeScene.Processing);
        p.Core.StepFilter(null, null);
        await p.Store.RefreshAsync();
        Assert.Equal(new FilterStepped(null, null), p.Store.FilterStepped);
        Assert.Null(p.Kept(FakeBackend.Q7).UpsampleFilter);
        Assert.Equal(0, p.Enhancers.FilterIndex);
        Assert.Equal("The processor could not keep up: the standard filter is on.", p.Enhancers.FilterNotice);
        // Taken over, not sent back: nothing to restart.
        Assert.Empty(p.Sent("set_dsp"));
        // Seen once.
        await p.Store.RefreshAsync();
        Assert.NotNull(p.Enhancers.FilterNotice);
        // Another filter picked: the notice goes.
        await p.Enhancers.PickFilter(1);
        Assert.Null(p.Store.FilterStepped);
        Assert.Null(p.Enhancers.FilterNotice);
    }

    [Fact]
    public async Task ADsdStepTheCoreTookIsKeptAndSaid()
    {
        var p = await Player.Loaded();
        await p.Enhancers.PickDsd(3);
        p.Core.StepDsd(128, 7);
        await p.Store.RefreshAsync();
        Assert.Equal(new DsdStepped(128, 7, "rate"), p.Store.DsdStepped);
        Assert.Equal(128, p.Kept(FakeBackend.Q7).DsdOut);
        Assert.Equal("The processor could not keep up: output lowered to DSD128.", p.Enhancers.DsdNotice);
        // Another output picked: the notice is the other's no more.
        p.Store.PickDevice(FakeBackend.Speakers);
        Assert.Null(p.Store.DsdStepped);
    }

    [Fact]
    public async Task DopIsKeptPerOutputAndRestartsOnlyWhatNeedsIt()
    {
        var p = await Player.Loaded();
        var o = p.Output;
        Assert.True(o.DopShown);
        Assert.False(o.Dop);
        Assert.StartsWith("DSD files go to FiiO Q7 as they are, up to DSD256.", o.DopHelp, StringComparison.Ordinal);
        // A PCM track playing: nothing to restart.
        o.SetDop(true);
        Assert.True(o.Dop);
        Assert.True(p.Store.Dop);
        Assert.Equal([FakeBackend.Q7], p.Settings.StringList("dopDevices"));
        Assert.Equal(0, p.Core.Plays);
        // With DSD output chosen it goes as DoP too: the track restarts in place, DoP said.
        await p.Enhancers.PickDsd(1);
        o.SetDop(false);
        Assert.Equal(1, p.Core.Plays);
        Assert.Equal("false", JsonNode.Parse(p.Sent("play_file").Last())!["dop"]!.ToJsonString());
        Assert.Empty(p.Settings.StringList("dopDevices"));
        // The speakers take no DoP: no switch.
        p.Store.PickDevice(FakeBackend.Speakers);
        Assert.False(o.DopShown);
    }

    [Fact]
    public async Task TheVolumeShowsWhereTheCoreHasOne()
    {
        var p = await Player.Loaded();
        var o = p.Output;
        await o.ReadVolumeAsync();
        Assert.True(o.VolumeShown);
        Assert.Equal(100, o.VolumeLevel);
        Assert.True(o.VolumeEnabled);
        Assert.Equal(p.Store.Strings.T("dev.volumeSoftware"), o.VolumeHelp);
        Assert.Equal(FakeBackend.Q7, (string?)p.LastSent("output_volume")["uid"]);

        o.PickVolume(60);
        Assert.Equal(60, o.VolumeLevel);
        await o.SendVolumeNowAsync();
        var sent = p.LastSent("set_output_volume");
        Assert.Equal(FakeBackend.Q7, (string?)sent["uid"]);
        Assert.Equal(60, (int?)sent["volume"]);
        await o.ReadVolumeAsync();
        Assert.Equal(60, o.VolumeLevel);

        // The speakers have no volume the core shows: no slider.
        p.Store.PickDevice(FakeBackend.Speakers);
        await o.ReadVolumeAsync();
        Assert.False(o.VolumeShown);
        Assert.Null(o.VolumeHelp);
    }

    [Fact]
    public async Task TheChannelCheckIsSentAndTheTrackComesBack()
    {
        var p = await Player.Loaded();
        Assert.True(p.Output.CanTest);
        await p.Output.ChannelTestAsync();
        Assert.Equal(FakeBackend.Q7, (string?)p.LastSent("channel_test")["deviceUid"]);
        Assert.True(p.Store.Testing);
        Assert.Equal("Channel check", p.Store.Title);
        Assert.Equal("First a low tone in the left ear, then a high one in the right", p.Store.Artist);
        Assert.Equal("Channel check", p.Store.Readout.Lamp);
        Assert.Equal("Test signal", p.Store.Readout.Source);
        // The panel says nothing of the check's signal.
        Assert.Null(p.Enhancers.FilterLoad);

        // Three seconds on, it is over: the queue's track again, from its start.
        p.Time.Advance(TimeSpan.FromSeconds(4));
        p.Store.PollNow();
        Assert.False(p.Store.Testing);
        Assert.Single(p.Sent("stop"));
        Assert.Equal(1, p.Core.Plays);
        Assert.Equal("I. Allegro", p.Store.Title);
        Assert.Equal("Bit-perfect", p.Store.Readout.Lamp);
        Assert.Equal(0, (double?)p.LastSent("play_file")["startAt"]);
    }

    [Fact]
    public async Task TheChannelCheckEndsHoweverItStops()
    {
        // The queue cleared under it: over, the transport keys back.
        var p = await Player.Loaded();
        await p.Output.ChannelTestAsync();
        Assert.True(p.Store.Testing);
        p.Store.ClearQueue();
        Assert.False(p.Store.Testing);

        // Its output failed: over, said, and nothing plays after it.
        p = await Player.Loaded();
        await p.Output.ChannelTestAsync();
        p.Core.Unplug();
        p.Store.PollNow();
        Assert.False(p.Store.Testing);
        Assert.Equal("err.test", p.Store.Error?.Key);
        Assert.Equal(0, p.Core.Plays);
        Assert.Null(p.Store.Now);

        // Stopped by the core (another app took the output, say): over too.
        p = await Player.Loaded();
        await p.Output.ChannelTestAsync();
        await new PlayerApi(p.Core).StopAsync();
        p.Store.PollNow();
        Assert.False(p.Store.Testing);
        Assert.Equal(0, p.Core.Plays);

        // Still sounding: it goes on.
        p = await Player.Loaded();
        await p.Output.ChannelTestAsync();
        p.Store.PollNow();
        Assert.True(p.Store.Testing);
    }

    [Fact]
    public async Task VolumeLevellingMeasuresAndAsksBeforeWritingTags()
    {
        var p = await Player.Loaded();
        var e = p.Enhancers;
        await e.RefreshLoudnessAsync();
        var line = Assert.Single(e.Levelling);
        Assert.Equal("Library measured: 812 of 1,026", line.Text);
        Assert.Equal(LevellingAction.Measure, line.Action);

        await e.Act(LevellingAction.Measure);
        Assert.Equal("true", p.LastSent("loudness_analyze")["start"]!.ToJsonString());
        Assert.Equal("Measuring the library: 812 of 1,026", e.Levelling[0].Text);
        await e.Act(LevellingAction.StopMeasuring);
        Assert.Equal("false", p.LastSent("loudness_analyze")["start"]!.ToJsonString());

        p.Core.Change(c => c.Loudness = c.Loudness with { Untagged = 5 });
        await e.RefreshLoudnessAsync();
        Assert.Equal("Measured, not yet in the files' tags: 5", e.Levelling[^1].Text);
        // Asked first: nothing written yet.
        await e.Act(LevellingAction.WriteTags);
        Assert.StartsWith("Write the measured loudness into the files' tags (ReplayGain)? Files: 5.", e.TagsQuestion, StringComparison.Ordinal);
        Assert.Empty(p.Sent("loudness_write_tags"));
        e.CancelTags();
        Assert.Null(e.TagsQuestion);
        await e.Act(LevellingAction.WriteTags);
        await e.ConfirmTags();
        Assert.Equal("true", p.LastSent("loudness_write_tags")["start"]!.ToJsonString());
        Assert.Equal("Written to tags: 5.", e.Levelling[^1].Text);
    }

    [Fact]
    public async Task FadesAndCrossfade()
    {
        var p = await Player.Loaded();
        var s = p.SettingsPage();
        // Off unless the listener turns it on (the start is in AFreshStartTurnsSmoothPauseOff).
        Assert.False(s.Fades);
        Assert.False(s.Crossfade);
        Assert.Equal(["2 s", "4 s", "6 s", "8 s", "12 s"], s.CrossfadeChoices);
        Assert.Equal(2, s.CrossfadeIndex);

        s.SetFades(true);
        Assert.Equal("true", p.LastSent("set_fades")["on"]!.ToJsonString());
        Assert.True(p.Settings.Bool("fades", false));
        Assert.True(s.Fades);

        s.SetFades(false);
        Assert.Equal("false", p.LastSent("set_fades")["on"]!.ToJsonString());
        Assert.False(p.Settings.Bool("fades", true));
        Assert.False(s.Fades);

        // Folders play through unless switched off.
        Assert.True(s.FolderPlayOn);
        s.SetFolderPlayOn(false);
        Assert.False(s.FolderPlayOn);
        Assert.False(p.Settings.Bool("folderPlayOn", true));
        s.SetFolderPlayOn(true);
        // Playing when headphones are connected: off, until switched on.
        Assert.False(s.PlayOnPlug);
        s.SetPlayOnPlug(true);
        Assert.True(s.PlayOnPlug);
        Assert.True(p.Settings.Bool("playOnPlug", false));
        Assert.True(p.Settings.Bool("folderPlayOn", false));

        s.SetCrossfade(true);
        Assert.Equal(6, (double?)p.LastSent("set_crossfade")["secs"]);
        s.PickCrossfadeLength(1);
        Assert.Equal(4, (double?)p.LastSent("set_crossfade")["secs"]);
        Assert.Equal(4, p.Settings.Double("crossfade", 0));
        s.SetCrossfade(false);
        Assert.Equal(0, (double?)p.LastSent("set_crossfade")["secs"]);
        // Back on: the length last picked.
        s.SetCrossfade(true);
        Assert.Equal(4, (double?)p.LastSent("set_crossfade")["secs"]);
        Assert.Equal(1, s.CrossfadeIndex);
    }

    [Fact]
    public async Task TheSettingsAreKeptAtTheNextStart()
    {
        var p = await Player.Loaded();
        p.Store.SetFades(true);
        p.Store.SetCrossfade(8);
        var again = new PlayerStore(new PlayerApi(p.Core), p.Settings, Texts.English, InlineDispatcher.Instance);
        p.Core.Asked.Clear();
        await again.LoadAsync();
        // Turned on, it stays on: the core is on by itself, so nothing is sent.
        Assert.True(again.Fades);
        Assert.DoesNotContain(p.Core.Asked, a => a.Command == "set_fades");
        Assert.Equal(8, again.Crossfade);
        Assert.Equal(8, (double?)p.LastSent("set_crossfade")["secs"]);
    }

    [Fact]
    public async Task AFreshStartTurnsSmoothPauseOff()
    {
        // Nothing saved: the core, on by itself, is told to leave the fades out.
        var p = await Player.Loaded();
        var fresh = new PlayerStore(new PlayerApi(p.Core), new UiSettings(new JsonObject()), Texts.English, InlineDispatcher.Instance);
        await fresh.LoadAsync();
        Assert.False(fresh.Fades);
        Assert.Equal("false", p.LastSent("set_fades")["on"]!.ToJsonString());
    }

    [Fact]
    public async Task TheLanguageShowsAtOnce()
    {
        var p = await Player.Loaded();
        var s = p.SettingsPage();
        Assert.Equal("System (English)", s.Languages[0]);
        Assert.Equal(UiLocale.All.Count + 1, s.Languages.Count);
        Assert.Equal(0, s.LanguageIndex);
        int russian = SettingsStore.LanguageCodes.ToList().IndexOf("ru");
        s.PickLanguage(russian);
        Assert.Equal("ru", p.Settings.String("language", ""));
        Assert.Equal("ru", p.Store.Strings.Locale.Code);
        Assert.Equal(russian, s.LanguageIndex);
        // Everything speaks it now, the panels too.
        Assert.Equal(Texts.Russian.T("enh.offShort"), p.Enhancers.DsdChoices[0]);
        Assert.Equal(Texts.Russian.T("settings.system", ("name", "English")), s.Languages[0]);
        s.PickLanguage(0);
        Assert.Equal(UiLocale.Auto, p.Settings.String("language", ""));
        Assert.Equal("en", p.Store.Strings.Locale.Code);
    }

    [Fact]
    public async Task RatingsAndLyricsAreKept()
    {
        var p = await Player.Loaded();
        var s = p.SettingsPage();
        Assert.False(s.Ratings);
        Assert.False(s.LyricsOnline);
        s.SetRatings(true);
        s.SetLyricsOnline(true);
        Assert.True(p.Settings.Bool("ratings", false));
        Assert.True(p.Settings.Bool("lyricsOnline", false));
        Assert.True(p.SettingsPage().Ratings);
    }

    [Fact]
    public async Task ThePhoneRemoteOnTheStandIn()
    {
        var p = await Player.Loaded();
        var s = p.SettingsPage();
        await s.LoadRemoteAsync();
        Assert.False(s.RemoteOn);
        Assert.Null(s.RemoteCode);

        await s.SetRemoteAsync(true);
        Assert.Equal("true", p.LastSent("remote_enable")["enabled"]!.ToJsonString());
        Assert.True(s.RemoteOn);
        Assert.StartsWith("http://192.168.1.20:7313/k/", s.Remote!.Url, StringComparison.Ordinal);
        Assert.Equal(264, s.RemoteCode!.Size);
        string url = s.Remote.Url!;

        await s.NewAddressAsync();
        Assert.Single(p.Sent("remote_new_address"));
        Assert.NotEqual(url, s.Remote!.Url);

        await s.SetRemoteAsync(false);
        Assert.False(s.RemoteOn);
        Assert.Null(s.RemoteCode);
    }

    [Fact]
    public async Task TheVersion()
    {
        var p = await Player.Loaded();
        Assert.Equal("Version 0.27.6", p.SettingsPage().VersionLine);
    }

    [Fact]
    public async Task PicksMadeBeforeTheCoreAnswersAreNotLost()
    {
        // A filter that takes a while to build, and two more picks meanwhile.
        var core = new FakeBackend(FakeScene.BitPerfect, new ManualTime());
        var slow = new SlowCore(core);
        var settings = new UiSettings(core.UiSettingsValues());
        var store = new PlayerStore(new PlayerApi(slow), settings, Texts.English, InlineDispatcher.Instance);
        store.AdoptQueue(core.SampleQueue, core.StartIndex);
        var panel = new EnhancersPanel(store, InlineDispatcher.Instance);
        await store.LoadAsync();
        core.Asked.Clear();
        slow.Held.Add("set_dsp");
        var filter = panel.PickFilter(2);
        var crossfeed = panel.PickCrossfeed(1);
        var level = panel.PickLevel(2);
        // Each shows at once, on top of the one before.
        Assert.Equal(UpsampleFilter.Minimum, store.Dsp.UpsampleFilter);
        Assert.Equal(Crossfeed.Light, store.Dsp.Crossfeed);
        Assert.Equal(LevelMode.Album, store.Dsp.Level);
        Assert.Equal(1, panel.CrossfeedIndex);
        // One at a time: the first is on its way; of the two waiting, only the latest goes.
        Assert.Equal(1, slow.Waiting);
        await slow.ReleaseAsync();
        await World.Until(() => slow.Waiting == 1);
        await slow.ReleaseAsync();
        await Task.WhenAll(filter, crossfeed, level);
        var sent = core.Asked.Where(a => a.Command == "set_dsp").Select(a => JsonNode.Parse(a.Args)!).ToList();
        Assert.Equal(2, sent.Count);
        Assert.Equal("minimum", (string?)sent[1]["upsampleFilter"]);
        Assert.Equal("light", (string?)sent[1]["crossfeed"]);
        var kept = settings.Decoded("dspByDevice", ModelJson.Default.DictionaryStringDspEntry)![FakeBackend.Q7].Settings;
        Assert.Equal(UpsampleFilter.Minimum, kept.UpsampleFilter);
        Assert.Equal(Crossfeed.Light, kept.Crossfeed);
        Assert.Equal(LevelMode.Album, kept.Level);
        Assert.Equal(kept, store.Dsp);
    }

    [Fact]
    public async Task AnotherOutputsFilterDoesNotHoldUpASwitch()
    {
        // A long filter still building for the FiiO, and the speakers picked meanwhile.
        var core = new FakeBackend(FakeScene.BitPerfect, new ManualTime());
        var slow = new SlowCore(core);
        var store = new PlayerStore(new PlayerApi(slow), new UiSettings(core.UiSettingsValues()), Texts.English, InlineDispatcher.Instance);
        store.AdoptQueue(core.SampleQueue, core.StartIndex);
        var panel = new EnhancersPanel(store, InlineDispatcher.Instance);
        await store.LoadAsync();
        core.Asked.Clear();
        slow.Held.Add("set_dsp");
        var filter = panel.PickFilter(2);
        Assert.Equal(1, slow.Waiting);
        store.PickDevice(FakeBackend.Speakers);
        // The speakers' settings go at once: they don't wait for the FiiO's filter.
        Assert.Equal(2, slow.Waiting);
        await slow.ReleaseAsync(1);
        await slow.ReleaseAsync();
        await filter;
        Assert.Equal(2, core.Asked.Count(a => a.Command == "set_dsp"));
    }

    [Fact]
    public async Task AVolumeStillToGoOutGoesToTheOutputItWasPickedFor()
    {
        var p = await Player.Loaded();
        var o = p.Output;
        await o.ReadVolumeAsync();
        o.PickVolume(40);
        Assert.Empty(p.Sent("set_output_volume"));
        // Another output picked before the slider rested: the level is the Q7's, sent to it.
        p.Store.PickDevice(FakeBackend.Speakers);
        var sent = JsonNode.Parse(Assert.Single(p.Sent("set_output_volume")))!;
        Assert.Equal(FakeBackend.Q7, (string?)sent["uid"]);
        Assert.Equal(40, (int?)sent["volume"]);
        // Nothing left for the speakers.
        await o.SendVolumeNowAsync();
        Assert.Single(p.Sent("set_output_volume"));
    }
}
