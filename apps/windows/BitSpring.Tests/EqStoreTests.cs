using BitSpring.Model;

namespace BitSpring.Tests;

// The equalizer's store on the stand-in core: what the Equalizer section does, as the web UI's
// Equalizer.svelte and HeadphonePicker.svelte do it, and what the player, the title bar and the
// Enhancers panel then show (the Apple app's EqStoreTests). Nothing here sounds: the stand-in
// plays nothing.

public sealed class EqStoreTests
{
    private static readonly Strings En = Texts.English;

    private sealed record Scene(EqStore Eq, PlayerStore Player, FakeBackend Core);

    /// <summary>The design's scene: "Living room" plays on the Q7, two more presets kept.</summary>
    private static async Task<Scene> Open(bool playing = true)
    {
        var core = new FakeBackend(FakeScene.BitPerfect, new ManualTime());
        if (playing)
        {
            core.PlayEqOnQ7();
        }
        var player = new PlayerStore(new PlayerApi(core), new UiSettings(core.UiSettingsValues()), En, InlineDispatcher.Instance);
        player.AdoptQueue(core.SampleQueue, core.StartIndex);
        await player.LoadAsync();
        var eq = new EqStore(new PlayerApi(core), player, InlineDispatcher.Instance);
        await eq.OpenAsync();
        return new Scene(eq, player, core);
    }

    private static EqPreset? Kept(FakeBackend core, string id) => core.Eq.State.Preset(id)?.Preset;

    [Fact]
    public async Task OpensOnThePresetThatPlays()
    {
        var (eq, player, _) = await Open();
        Assert.Equal("eq1", eq.EditId);
        Assert.True(eq.Heard);
        Assert.Equal("Living room", eq.Draft?.Name);
        Assert.Equal(10, eq.Draft?.Bands.Count);
        Assert.Equal("Living room", player.EqName);
        Assert.Equal("Living room", player.Now?.Signal.Eq);
        Assert.Equal(SignalState.Processed, player.SignalState);
        Assert.Equal(["enh.on.eq"], Enhancers.ActiveProcessing(player.Dsp, player.EqName));
    }

    [Fact]
    public async Task InBitPerfectModeThePresetIsKeptButNotHeard()
    {
        var (eq, player, core) = await Open();
        player.SetBitPerfectMode(true);
        // The switch stays the output's; the core passes the EQ by, so it isn't heard, and
        // Compare (enabled by Heard on the page) means nothing.
        Assert.True(eq.Bound);
        Assert.False(eq.Heard);
        Assert.Equal("eq1", eq.EditId);
        // The switch turns the output's EQ off, as it shows it on.
        await eq.ToggleOnAsync();
        Assert.False(eq.Bound);
        Assert.False(eq.Heard);
        await eq.ToggleOnAsync();
        Assert.True(eq.Bound);
        player.SetBitPerfectMode(false);
        Assert.True(eq.Heard);
        Assert.Empty(core.BitPerfectOutputs);
    }

    [Fact]
    public async Task OffOnTheQ7TheDesignsPresetsAreKeptAndItPlaysBitPerfect()
    {
        var (eq, player, _) = await Open(playing: false);
        Assert.Equal("eq1", eq.EditId);
        Assert.False(eq.Heard);
        Assert.Equal(3, eq.Eqs?.Presets.Count);
        Assert.Null(player.EqName);
        Assert.Equal(SignalState.BitPerfect, player.SignalState);
        // The mock's list: what each is made of.
        Assert.Equal(["10 bands", "6 bands", "3 bands, linear phase"], eq.Eqs!.Presets.Select(p => En.PresetMeta(p.Preset)));
        Assert.Equal(-4.4, eq.Draft?.Preamp);
        Assert.Equal(new EqBand { Freq = 500, Gain = -1.8, Q = 1.41 }, eq.Draft?.Bands[4]);
    }

    [Fact]
    public async Task ADragIsHeardAtOnceAndWrittenWhenItEnds()
    {
        var (eq, _, core) = await Open();
        for (double f = 1000; f <= 1400; f += 50)
        {
            eq.DragBand(5, f, f / 200, final: false);
        }
        await eq.SettledAsync();
        // Heard: the core has the latest; not written yet, no undo step.
        Assert.Equal(1400, Kept(core, "eq1")?.Bands[5].Freq);
        Assert.Equal(0, core.Eq.Writes);
        Assert.False(eq.CanUndo);
        eq.Commit();
        await eq.SettledAsync();
        Assert.Equal(1, core.Eq.Writes);
        Assert.True(eq.CanUndo);
        Assert.Equal(7, eq.Draft?.Bands[5].Gain);
        eq.Undo();
        await eq.SettledAsync();
        Assert.Equal(1000, eq.Draft?.Bands[5].Freq);
        Assert.Equal(1000, Kept(core, "eq1")?.Bands[5].Freq);
        Assert.True(eq.CanRedo);
        eq.Redo();
        await eq.SettledAsync();
        Assert.Equal(1400, Kept(core, "eq1")?.Bands[5].Freq);
    }

    [Fact]
    public async Task BandsAddedChangedAndRemoved()
    {
        var (eq, _, core) = await Open();
        eq.AddBand();
        await eq.SettledAsync();
        Assert.Equal(11, eq.Draft?.Bands.Count);
        Assert.Equal(10, eq.SelectedBand);
        eq.PatchBand(10, b => b with { Kind = FilterKind.HighPass, Slope = 24, Channels = BandChannels.Left });
        await eq.SettledAsync();
        Assert.Equal(new EqBand { Kind = FilterKind.HighPass, Freq = eq.Draft!.Bands[10].Freq, Q = 1.41, Slope = 24, Channels = BandChannels.Left }, Kept(core, "eq1")?.Bands[10]);
        eq.RemoveBand(10);
        await eq.SettledAsync();
        Assert.Equal(10, Kept(core, "eq1")?.Bands.Count);
        Assert.Null(eq.SelectedBand);
        eq.Patch(p => p with { AutoPreamp = false, Preamp = -1.5 });
        await eq.SettledAsync();
        Assert.True(EqMath.Clips(eq.Draft!));
        // A double-click on the curve: a band there, selected.
        eq.AddBand(3000, 4);
        Assert.Equal(new EqBand { Freq = 3000, Gain = 4, Q = 1.41 }, eq.Draft!.Bands[10]);
        Assert.Equal(10, eq.SelectedBand);
    }

    [Fact]
    public async Task OffOnAndCompare()
    {
        var (eq, player, _) = await Open();
        await eq.ToggleOnAsync();
        Assert.False(eq.Heard);
        // Off: the Allegro goes to the DAC untouched again, and the title bar says so.
        Assert.Null(player.Now?.Signal.Eq);
        Assert.Equal(SignalState.BitPerfect, player.SignalState);
        Assert.Null(player.EqName);
        await eq.ToggleOnAsync();
        Assert.True(eq.Heard);
        Assert.Equal(SignalState.Processed, player.SignalState);
        Assert.Equal("Living room", player.EqName);
        await eq.ToggleCompareAsync();
        Assert.True(eq.Bypass);
        await eq.ToggleCompareAsync();
        Assert.False(eq.Bypass);
    }

    [Fact]
    public async Task PresetsMadeRenamedCopiedAndDeleted()
    {
        var (eq, player, core) = await Open();
        await eq.CreateAsync(EqTemplate.All[3].Make(eq.FreshName(En.T("eq.tpl.tone"))));
        string made = eq.EditId!;
        Assert.NotEqual("eq1", made);
        Assert.Equal("Bass, mids, treble", eq.Draft?.Name);
        // A new preset plays where it was made, and only there.
        Assert.True(eq.Heard);
        Assert.Equal(DeviceEq.PresetOf(made), core.Eq.State.Devices[FakeBackend.Q7]);
        eq.Rename("  Evening ");
        await eq.SettledAsync();
        Assert.Equal("Evening", core.Eq.State.Preset(made)?.Name);
        Assert.Equal("Evening", player.Now?.Signal.Eq);
        eq.Rename("   ");
        Assert.Equal("Evening", eq.Draft?.Name);
        await eq.DuplicateAsync(En.T("eq.copyName", ("name", "Evening")));
        Assert.Equal("Evening copy", eq.Draft?.Name);
        await eq.DuplicateAsync(En.T("eq.copyName", ("name", "Evening")));
        Assert.Equal("Evening copy 2", eq.Draft?.Name);
        // Delete asks first.
        string doomed = eq.EditId!;
        await eq.RemoveAsync();
        Assert.True(eq.ConfirmDelete);
        Assert.NotNull(core.Eq.State.Preset(doomed));
        await eq.RemoveAsync();
        Assert.Null(core.Eq.State.Preset(doomed));
        // The output that played it goes to off; the editor shows another.
        Assert.False(eq.Heard);
        Assert.NotNull(eq.EditId);
        await eq.ChooseAsync("eq1");
        Assert.True(eq.Heard);
        Assert.Equal("eq1", eq.EditId);
    }

    [Fact]
    public async Task DeleteDisarmsByItself()
    {
        var core = new FakeBackend(FakeScene.BitPerfect, new ManualTime());
        var player = new PlayerStore(new PlayerApi(core), new UiSettings(core.UiSettingsValues()), En, InlineDispatcher.Instance);
        await player.LoadAsync();
        var clock = new TimerClock();
        var eq = new EqStore(new PlayerApi(core), player, InlineDispatcher.Instance, clock);
        await eq.OpenAsync();
        await eq.RemoveAsync();
        Assert.True(eq.ConfirmDelete);
        clock.Advance(TimeSpan.FromSeconds(3.1));
        Assert.False(eq.ConfirmDelete);
        Assert.Equal(3, core.Eq.State.Presets.Count);
    }

    [Fact]
    public async Task EachOutputHasItsOwn()
    {
        var (eq, player, _) = await Open();
        player.PickDevice(FakeBackend.Speakers);
        // Nothing of its own there: the one chosen last, off.
        Assert.Equal("eq1", eq.EditId);
        Assert.False(eq.Heard);
        await eq.ChooseAsync("eq3");
        Assert.True(eq.Heard);
        Assert.Equal("Late night", eq.Draft?.Name);
        player.PickDevice(FakeBackend.Q7);
        Assert.Equal("eq1", eq.EditId);
        Assert.True(eq.Heard);
    }

    [Fact]
    public async Task ImportedPastedAndRefused()
    {
        var (eq, player, _) = await Open();
        const string text = "Preamp: -6.4 dB\nFilter 1: ON LSC Fc 105 Hz Gain 6.0 dB Q 0.70\nFilter 2: ON PK Fc 2700 Hz Gain -3.1 dB Q 1.41";
        Assert.True(await eq.ImportTextAsync(text, "  ", En.T("eq.defaultName")));
        Assert.Equal(new EqNote.Imported(1), eq.Note);
        Assert.Equal("1 preset imported", En.EqNoteText(eq.Note!));
        Assert.Equal("My EQ", eq.Draft?.Name);
        Assert.Equal([FilterKind.LowShelf, FilterKind.Peak], eq.Draft?.Bands.Select(b => b.Kind));
        Assert.Equal(-6.4, eq.Draft?.Preamp);
        Assert.Equal("My EQ", player.Now?.Signal.Eq);
        // Not a preset: the dialog stays, with the core's refusal in the web UI's words.
        Assert.False(await eq.ImportTextAsync("Hello, these are my favourite settings!", "", "x"));
        Assert.Equal("eqFormat", eq.Error?.Code);
        Assert.StartsWith("this isn't an equalizer preset", En.ErrorText(eq.Error!), StringComparison.Ordinal);
        Assert.False(await eq.ImportTextAsync("Preamp: 0 dB", "", "x"));
        Assert.Equal("eqEmpty", eq.Error?.Code);
        Assert.Equal("the preset has no filters", En.ErrorText(eq.Error!));
    }

    [Fact]
    public async Task ExportedAndReadBackTheSame()
    {
        var (eq, _, _) = await Open();
        string folder = Path.Join(Path.GetTempPath(), $"eq-export-{Guid.NewGuid():N}");
        Directory.CreateDirectory(folder);
        try
        {
            Assert.Equal("Living room.txt", eq.ExportName(EqFormat.Apo, all: false));
            Assert.Equal("Living room GraphicEQ.txt", eq.ExportName(EqFormat.GraphicEq, all: false));
            Assert.Equal("BitSpring EQ.json", eq.ExportName(EqFormat.Hifi, all: true));
            var original = eq.Draft!;
            string file = Path.Join(folder, eq.ExportName(EqFormat.Hifi, all: false));
            await eq.ExportFileAsync(EqFormat.Hifi, all: false, file);
            Assert.Equal(new EqNote.Saved(file), eq.Note);
            Assert.True(File.Exists(file));
            await eq.ImportFilesAsync([file]);
            Assert.Equal(new EqNote.Imported(1), eq.Note);
            Assert.NotEqual("eq1", eq.EditId);
            Assert.Equal(original, eq.Draft);
            // The text copied is the core's.
            string copied = "";
            await eq.CopyTextAsync(t => copied = t);
            Assert.StartsWith("# Living room", copied, StringComparison.Ordinal);
            Assert.Contains("Filter 1: ON PK Fc 31.5 Hz Gain 3.4 dB Q 1.41", copied, StringComparison.Ordinal);
            Assert.Equal(new EqNote.Copied(), eq.Note);
            // A file that isn't there: the core's words for it.
            await eq.ImportFilesAsync([Path.Join(folder, "nowhere.txt")]);
            Assert.Equal("profileUnreadable", eq.Error?.Code);
            // Every preset, the backup.
            Assert.Equal(4, eq.ExportIds(all: true).Count);
        }
        finally
        {
            Directory.Delete(folder, recursive: true);
        }
    }

    [Fact]
    public async Task AHeadphoneProfileFromTheCatalogue()
    {
        var (eq, player, _) = await Open();
        var (builtIn, error) = await eq.BuiltInProfilesAsync();
        Assert.Null(error);
        var index = new HeadphoneIndex(builtIn, await eq.CatalogAsync(refresh: false));
        Assert.True(index.Models.Count > 1000);
        var hd650 = index.Search("hd650")[0];
        Assert.Equal("Sennheiser HD 650", hd650.Name);
        Assert.True(hd650.Popular);
        // Measured by several: the most careful first.
        Assert.Equal("oratory1990", hd650.Measures[0].Source);
        var pick = hd650.Measures.First(m => m.Index is not null);
        await eq.AddProfileAsync(hd650.Name, pick.Index, pick.Source);
        Assert.Equal("Sennheiser HD 650 (oratory1990)", eq.Draft?.Name);
        Assert.True(eq.Heard);
        Assert.Equal("Sennheiser HD 650 (oratory1990)", player.Now?.Signal.Eq);
        Assert.Equal(new EqNote.Imported(1), eq.Note);
        // A built-in one, by its name alone.
        await eq.AddProfileAsync("AirPods Pro", null, "oratory1990");
        Assert.Equal("AirPods Pro", eq.Draft?.Name);
    }

    [Fact]
    public async Task TheCatalogueComesWhenTheBuiltInProfilesDoNot()
    {
        var (eq, _, core) = await Open();
        core.Refuse("eq_headphones");
        // (HeadphonePicker.svelte: the error said, the catalogue asked for all the same.)
        var (built, error) = await eq.BuiltInProfilesAsync();
        Assert.Empty(built);
        Assert.NotNull(error);
        var index = new HeadphoneIndex(built, await eq.CatalogAsync(refresh: false));
        Assert.True(index.Models.Count > 1000);
        Assert.Equal("Sennheiser HD 650", index.Search("hd650")[0].Name);
        // Nothing is "popular" without the built-in list: nothing listed before anyone types.
        Assert.Empty(index.Search(""));
        core.Refuse("eq_headphones", false);
        var again = await eq.BuiltInProfilesAsync();
        Assert.Null(again.Error);
        Assert.Equal(FakeEq.BuiltIn.Count, again.Profiles.Count);
    }

    [Fact]
    public async Task TheStartAdoptsAndTheHintOffersTheHeadphonesProfiles()
    {
        var (_, player, core) = await Open();
        Assert.Contains(core.Asked, a => a.Command == "eq_adopt" && a.Args.Contains(FakeBackend.Q7, StringComparison.Ordinal));
        Assert.True(player.EqAdopted);
        // The Q7 isn't Bluetooth: nothing to offer.
        Assert.Null(player.EqHint);
        // The WH-1000XM5 are, and their EQ was never set up.
        player.PickDevice(FakeBackend.Headphones);
        Assert.Equal("Sony WH-1000XM5", player.EqHint);
        player.DismissEqHint(FakeBackend.Headphones);
        Assert.Null(player.EqHint);
    }

    [Fact]
    public async Task NothingKeptTheEmptyState()
    {
        var core = new FakeBackend(FakeScene.Empty, new ManualTime());
        var player = new PlayerStore(new PlayerApi(core), new UiSettings(core.UiSettingsValues()), En, InlineDispatcher.Instance);
        await player.LoadAsync();
        var eq = new EqStore(new PlayerApi(core), player, InlineDispatcher.Instance);
        await eq.OpenAsync();
        Assert.Null(eq.Draft);
        Assert.Null(eq.EditId);
        await eq.CreateAsync(EqTemplate.All[1].Make(eq.FreshName(En.T("eq.defaultName"))));
        Assert.Equal("My EQ", eq.Draft?.Name);
        Assert.True(eq.Heard);
    }
}

public sealed class HeadphoneSearchTests
{
    private static readonly HeadphoneIndex Index = new(FakeEq.BuiltIn, FakeEq.Catalog);

    [Fact]
    public void EveryWordTypedIsInTheName()
    {
        // Nothing typed: the popular models, by name.
        var popular = Index.Search("");
        Assert.Equal(FakeEq.BuiltIn.Count, popular.Count);
        Assert.Equal("AirPods Max", popular[0].Name);
        Assert.All(Index.Search("sony 1000xm").Take(3), m => Assert.StartsWith("Sony W", m.Name, StringComparison.Ordinal));
        // Starts with it, before a word starting with it, before anywhere.
        var pro = Index.Search("pro");
        Assert.True(pro[0].Compact.StartsWith("pro", StringComparison.Ordinal) || pro[0].Key.Contains(" pro", StringComparison.Ordinal));
        Assert.Empty(Index.Search("zzzz"));
        // The stand-in's catalogue finds the design mock's five for "hd 6".
        Assert.Equal(
            ["Sennheiser HD 600", "Sennheiser HD 650", "Sennheiser HD 660S2", "Sennheiser HD 6XX", "Sennheiser HD 660 S"],
            Index.Search("hd 6").Select(m => m.Name));
        Assert.Equal(3, Index.Search("hd 600")[0].Measures.Count);
        // Accents and punctuation don't matter.
        Assert.Equal("Sennheiser HD 600", Index.Search("Senn-héiser hd 600")[0].Name);
    }

    [Fact]
    public void TheMatchedPartsAreMarked()
    {
        var p = HeadphoneIndex.Pieces("Sennheiser HD 600", "hd600");
        Assert.Equal(["Sennheiser ", "HD 600"], p.Select(x => x.Text));
        Assert.Equal([false, true], p.Select(x => x.Hit));
        Assert.Equal(["AKG K371"], HeadphoneIndex.Pieces("AKG K371", "").Select(x => x.Text));
    }
}

public sealed class EqWordsTests
{
    [Fact]
    public void TheEditorsNumbersInWords()
    {
        var en = Texts.English;
        Assert.Equal("+3.5", en.Signed(3.5));
        Assert.Equal("−2", en.Signed(-2));
        // An automatic preamp of a hair below nothing reads 0, not −0.
        Assert.Equal("0", en.Signed(-0.00001));
        Assert.Equal("1 band, curve, linear phase", en.PresetMeta(new EqPreset { Bands = [new EqBand()], Curve = [new CurvePoint(20, 1)], Phase = EqPhase.Linear }));
        Assert.Equal("1.25 kHz", en.Hertz(1250));
        Assert.Equal("440 Hz", en.Hertz(440));
        Assert.Equal("10k", en.HertzTick(10000));
        Assert.Equal("R 1.5", en.BalanceText(1.5));
        Assert.Equal("L 2", en.BalanceText(-2));
        Assert.Equal("centre", en.BalanceSpoken(0));
        Assert.Equal("Band 3, Peak, 1,000 Hz, +3 dB, Q 1.41", en.BandLabel(new EqBand { Freq = 1000, Gain = 3, Q = 1.41 }, 2));
        Assert.Equal("2230", en.PlainNum(2230));
        Assert.Equal("2 presets imported", en.EqNoteText(new EqNote.Imported(2)));
        Assert.Equal("2230,5", Texts.Russian.PlainNum(2230.5));
        Assert.Equal(2230.5, EqMath.ParseTyped(Texts.Russian.PlainNum(2230.5), k: true));
    }

    [Fact]
    public void ThePhaseHelpIsCutAfterItsName()
    {
        var en = Texts.English;
        Assert.Equal(("Minimum phase", "No pre-ringing, and every change is heard at once."), en.SplitHelp(en.T("eq.phaseHelp.minimum")));
        Assert.Equal("Linear phase", en.SplitHelp(en.T("eq.phaseHelp.linear"))?.Name);
        Assert.Equal("for FiiO Q7", en.ForOutput("FiiO Q7"));
    }
}

/// <summary>A clock whose timers fire only when it is moved on: for the 3 seconds Delete waits.</summary>
internal sealed class TimerClock : TimeProvider
{
    private readonly List<Timer> timers = [];
    private TimeSpan now;

    public void Advance(TimeSpan by)
    {
        now += by;
        foreach (var t in timers.ToList())
        {
            if (t.Due is { } due && due <= now)
            {
                t.Due = null;
                t.Callback(t.State);
            }
        }
    }

    public override ITimer CreateTimer(TimerCallback callback, object? state, TimeSpan dueTime, TimeSpan period)
    {
        var timer = new Timer(this, callback, state);
        timer.Change(dueTime, period);
        timers.Add(timer);
        return timer;
    }

    private sealed class Timer(TimerClock clock, TimerCallback callback, object? state) : ITimer
    {
        public TimeSpan? Due { get; set; }

        public TimerCallback Callback { get; } = callback;

        public object? State { get; } = state;

        public bool Change(TimeSpan dueTime, TimeSpan period)
        {
            Due = dueTime == Timeout.InfiniteTimeSpan ? null : clock.now + dueTime;
            return true;
        }

        public void Dispose() => Due = null;

        public ValueTask DisposeAsync()
        {
            Due = null;
            return ValueTask.CompletedTask;
        }
    }
}
