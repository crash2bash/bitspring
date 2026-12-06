using System.Diagnostics;
using System.Text.Json;
using System.Text.Json.Nodes;
using BitSpring.App;
using BitSpring.Core;
using BitSpring.Model;

namespace BitSpring.Tests;

/// <summary>What each build is: its folders, its updater, its streaming, its settings import, its command line.</summary>
public sealed class ChannelTests
{
    [Theory]
    [InlineData("Dev", AppBuild.Development)]
    [InlineData("dev", AppBuild.Development)]
    [InlineData("Website", AppBuild.Website)]
    [InlineData("STORE", AppBuild.Store)]
    [InlineData(" store ", AppBuild.Store)]
    [InlineData("", AppBuild.Development)]
    [InlineData(null, AppBuild.Development)]
    [InlineData("beta", AppBuild.Development)]
    public void ANameIsABuild(string? name, AppBuild build) => Assert.Equal(build, Channels.Parse(name));

    [Theory]
    [InlineData(AppBuild.Development, "dev", "app.bitspring.dev", false, true, false, true)]
    [InlineData(AppBuild.Website, "website", "dev.local.hifi", true, true, true, false)]
    [InlineData(AppBuild.Store, "store", "app.bitspring.player", false, false, true, false)]
    public void EachBuildHasItsFoldersAndFeatures(AppBuild build, string core, string identifier, bool updates, bool streaming, bool imports, bool foldersOption)
    {
        Assert.Equal(core, build.CoreName());
        Assert.Equal(identifier, CoreFolders.IdentifierOf(build));
        Assert.Equal(updates, build.UpdatesItself());
        Assert.Equal(streaming, build.HasStreaming());
        Assert.Equal(imports, build.ImportsWebSettings());
        Assert.Equal(foldersOption, build.LetsFoldersChange());
    }

    [Theory]
    [InlineData(AppBuild.Development)]
    [InlineData(AppBuild.Website)]
    [InlineData(AppBuild.Store)]
    public void ABuildKeepsToItsOwnFoldersByDefault(AppBuild build)
    {
        var o = StartOptions.Parse([], build);
        Assert.Equal(build, o.Channel);
        Assert.Equal(build, o.Folders);
        Assert.Equal(FakeUpdate.None, o.Update);
        Assert.Null(o.DebugTask);
    }

    [Fact]
    public void OnlyTheDevelopmentBuildHearsFolders()
    {
        Assert.Equal(AppBuild.Website, StartOptions.Parse(["--folders=website"]).Folders);
        Assert.Equal(AppBuild.Website, StartOptions.Parse(["--folders=dev"], AppBuild.Website).Folders);
        Assert.Equal(AppBuild.Store, StartOptions.Parse(["--folders=website"], AppBuild.Store).Folders);
    }

    [Fact]
    public void AnotherBuildIsLookedAtOnlyOnTheStandIn()
    {
        Assert.Equal(AppBuild.Store, StartOptions.Parse(["--channel=store", "--fake"]).Channel);
        Assert.Equal(AppBuild.Website, StartOptions.Parse(["--fake", "--channel=website"]).Channel);
        // The real core keeps to the build's own; a released build hears none of it.
        Assert.Equal(AppBuild.Development, StartOptions.Parse(["--channel=website"]).Channel);
        Assert.Equal(AppBuild.Store, StartOptions.Parse(["--fake", "--channel=website"], AppBuild.Store).Channel);
        Assert.Equal(AppBuild.Development, StartOptions.Parse(["--fake", "--channel=beta"]).Channel);
    }

    [Theory]
    [InlineData("--update=available", FakeUpdate.Available)]
    [InlineData("--update=latest", FakeUpdate.Latest)]
    [InlineData("--update=installing", FakeUpdate.Installing)]
    [InlineData("--update=soon", FakeUpdate.None)]
    public void TheStandInsUpdate(string arg, FakeUpdate update)
    {
        Assert.Equal(update, StartOptions.Parse(["--fake", arg]).Update);
        Assert.Equal(FakeUpdate.None, StartOptions.Parse([arg]).Update);
    }

    [Fact]
    public void TheTestsTasks()
    {
        var o = StartOptions.Parse([@"--web-profile-make=C:\t\profile", @"--web-values=C:\t\values.json"]);
        Assert.Equal(("web-profile-make", @"C:\t\profile", (string?)@"C:\t\values.json"), o.DebugTask);
        Assert.Equal(("web-import-check", @"C:\t\root", (string?)null), StartOptions.Parse([@"--web-import-check=C:\t\root"]).DebugTask);
    }
}

/// <summary>The Tauri app's web UI settings, taken over (as WebSettingsImport.kt and .swift).</summary>
public sealed class WebSettingsImportTests
{
    private static JsonObject Map(params (string Key, string Text)[] local) =>
        WebSettingsImport.Map(local.ToDictionary(p => p.Key, p => p.Text));

    [Fact]
    public void EachKeyWithItsType()
    {
        var m = Map(
            ("device", "\"{0.0.0.00000000}.{abc}\""),
            ("exclusive", "false"),
            ("dopDevices", "[\"a\", 3, \"b\"]"),
            ("fades", "false"),
            ("crossfade", "6"),
            ("shuffle", "true"),
            ("repeat", "\"all\""),
            ("lib.view", "\"tracks\""),
            ("lib.trackAsc", "false"),
            ("ratings", "true"),
            ("lyricsOnline", "true"),
            ("stream.service", "\"tidal\""),
            ("eqHintDismissed", "[\"bt:1\"]"));
        Assert.Equal("{0.0.0.00000000}.{abc}", m["device"]!.GetValue<string>());
        Assert.False(m["exclusive"]!.GetValue<bool>());
        Assert.Equal(["a", "b"], m["dopDevices"]!.AsArray().Select(n => n!.GetValue<string>()));
        Assert.False(m["fades"]!.GetValue<bool>());
        Assert.Equal(6, m["crossfade"]!.GetValue<double>());
        Assert.True(m["shuffle"]!.GetValue<bool>());
        Assert.Equal("all", m["repeat"]!.GetValue<string>());
        Assert.Equal("tracks", m["lib.view"]!.GetValue<string>());
        Assert.False(m["lib.trackAsc"]!.GetValue<bool>());
        Assert.True(m["ratings"]!.GetValue<bool>());
        Assert.True(m["lyricsOnline"]!.GetValue<bool>());
        Assert.Equal("tidal", m["stream.service"]!.GetValue<string>());
        Assert.Equal(["bt:1"], m["eqHintDismissed"]!.AsArray().Select(n => n!.GetValue<string>()));
        // What the app then reads, through its own settings.
        var settings = new UiSettings(m);
        Assert.False(settings.Bool("exclusive", true));
        Assert.Equal(6, settings.Double("crossfade", 0));
        Assert.Equal(["a", "b"], settings.StringList("dopDevices"));
    }

    [Fact]
    public void AValueOfTheWrongTypeIsSkippedNotTheRest()
    {
        var m = Map(("exclusive", "\"yes\""), ("crossfade", "-2"), ("repeat", "1"), ("dopDevices", "{}"), ("shuffle", "not json"), ("fades", "true"));
        Assert.Equal(["fades"], m.Select(p => p.Key));
    }

    [Fact]
    public void ANameTheWebUiNeverWroteIsLeftOut()
    {
        var m = Map(
            ("repeat", "\"sometimes\""),
            ("screen", "\"radio\""),
            ("npFace", "\"vinyl\""),
            ("lib.view", "\"Tracks\""),
            ("lib.albumSort", "\"mood\""),
            ("lib.trackSort", "\"bpm\""),
            ("stream.service", "\"spotify\""),
            ("stream.tab", "\"mixes\""),
            ("device", "\"any text at all\""));
        Assert.Equal(["device"], m.Select(p => p.Key));
        var ok = Map(
            ("repeat", "\"one\""),
            ("screen", "\"eq\""),
            ("npFace", "\"signal\""),
            ("lib.view", "\"folders\""),
            ("lib.albumSort", "\"added\""),
            ("lib.trackSort", "\"dr\""),
            ("stream.service", "\"qobuz\""),
            ("stream.tab", "\"playlists\""));
        Assert.Equal(8, ok.Count);
        Assert.Equal("dr", ok["lib.trackSort"]!.GetValue<string>());
    }

    [Theory]
    [InlineData("de", "de")]
    [InlineData("\"ru\"", "ru")]
    [InlineData("auto", null)]
    [InlineData("klingon", null)]
    public void TheLanguageAsTyped(string stored, string? taken)
    {
        var m = Map(("language", stored));
        Assert.Equal(taken, m["language"]?.GetValue<string>());
    }

    [Fact]
    public void TheLookAndUnknownKeysStayBehind()
    {
        var m = Map(("look", "\"glass\""), ("someday", "1"), ("dsp", "{\"eqPath\": \"C:\\\\eq.txt\"}"));
        Assert.Empty(m);
    }

    [Fact]
    public void EachOutputsProcessingThatReads()
    {
        string byDevice = """
            {
              "dac": { "name": "FiiO Q7", "settings": { "upsampleKhz": 192, "headroom": false } },
              "bad": { "name": "Odd", "settings": { "upsampleTaps": "many" } },
              "nope": 3
            }
            """;
        var m = Map(("dspByDevice", byDevice));
        var kept = m["dspByDevice"]!.AsObject();
        Assert.Equal(["dac"], kept.Select(p => p.Key));
        var entry = kept["dac"].Deserialize(ModelJson.Default.DspEntry)!;
        Assert.Equal("FiiO Q7", entry.Name);
        Assert.Equal(192, entry.Settings.UpsampleKhz);
        Assert.False(entry.Settings.Headroom);
    }

    [Fact]
    public void TheOneOldProcessingGoesToTheOutputPickedThen()
    {
        var m = Map(("device", "\"dac-1\""), ("dsp", "{\"upsampleKhz\": 96, \"eqPath\": null}"));
        var entry = m["dspByDevice"]!["dac-1"].Deserialize(ModelJson.Default.DspEntry)!;
        Assert.Equal(96, entry.Settings.UpsampleKhz);
        Assert.Equal("dac-1", entry.Name);
        // Not over a dspByDevice, not as the defaults, not without an output.
        Assert.False(Map(("device", "\"dac-1\""), ("dsp", "{\"upsampleKhz\": 96}"), ("dspByDevice", "{}"))["dspByDevice"]!.AsObject().Count > 0);
        Assert.Null(Map(("device", "\"dac-1\""), ("dsp", "{}"))["dspByDevice"]);
        Assert.Null(Map(("dsp", "{\"upsampleKhz\": 96}"))["dspByDevice"]);
    }
}

/// <summary>When the import runs, what it writes, and how a failed read is tried again.</summary>
public sealed class WebImportTests : IDisposable
{
    private readonly string data = Path.Join(Path.GetTempPath(), "bitspring-import-" + Guid.NewGuid().ToString("N"));

    public void Dispose()
    {
        if (Directory.Exists(data))
        {
            Directory.Delete(data, recursive: true);
        }
    }

    private string SettingsFile => Path.Join(data, UiSettings.FileName);

    private string Counter => Path.Join(data, WebImport.CounterFile);

    private static Func<CancellationToken, Task<WebStorage>> Reads(params (string, string)[] values) =>
        _ => Task.FromResult(new WebStorage { Values = values.ToDictionary(v => v.Item1, v => v.Item2) });

    private static Task<WebStorage> Fails(CancellationToken cancel) => throw new InvalidOperationException("no WebView2");

    private JsonObject Saved() => (JsonObject)JsonNode.Parse(File.ReadAllText(SettingsFile))!;

    [Fact]
    public async Task TheFirstStartTakesTheOldSettingsOverOnce()
    {
        Assert.Equal(WebImportResult.Imported, await WebImport.RunAsync(data, Reads(("fades", "false"), ("language", "de"))));
        Assert.False(Saved()["fades"]!.GetValue<bool>());
        Assert.Equal("de", Saved()["language"]!.GetValue<string>());
        Assert.False(File.Exists(Counter));
        // Never again: the settings are there.
        int reads = 0;
        Assert.Equal(WebImportResult.NotNeeded, await WebImport.RunAsync(data, _ => { reads++; return Task.FromResult(WebStorage.None); }));
        Assert.Equal(0, reads);
    }

    [Fact]
    public async Task NoOldProfileMarksItDone()
    {
        Assert.Equal(WebImportResult.NothingThere, await WebImport.RunAsync(data, _ => Task.FromResult(WebStorage.None)));
        Assert.Empty(Saved());
        Assert.False(WebImport.Needed(data));
    }

    [Fact]
    public async Task AFailedReadIsTriedAgainThenGivenUp()
    {
        Assert.Equal(WebImportResult.Failed, await WebImport.RunAsync(data, Fails));
        Assert.False(File.Exists(SettingsFile));
        Assert.Equal("1", File.ReadAllText(Counter));
        // Meanwhile the app ran on its defaults and saved a change: the import is still owed.
        File.WriteAllText(SettingsFile, """{"shuffle": true, "fades": true}""");
        Assert.True(WebImport.Needed(data));
        Assert.Equal(WebImportResult.Failed, await WebImport.RunAsync(data, Fails));
        Assert.Equal("2", File.ReadAllText(Counter));
        Assert.Equal(WebImportResult.GaveUp, await WebImport.RunAsync(data, Fails));
        Assert.False(File.Exists(Counter));
        Assert.True(Saved()["shuffle"]!.GetValue<bool>());
        Assert.False(WebImport.Needed(data));
    }

    [Fact]
    public async Task AReadThatWorksLaterGoesOverWhatWasSavedMeanwhile()
    {
        await WebImport.RunAsync(data, Fails);
        File.WriteAllText(SettingsFile, """{"shuffle": true, "fades": true}""");
        Assert.Equal(WebImportResult.Imported, await WebImport.RunAsync(data, Reads(("fades", "false"))));
        Assert.True(Saved()["shuffle"]!.GetValue<bool>());
        Assert.False(Saved()["fades"]!.GetValue<bool>());
        Assert.False(File.Exists(Counter));
    }

    [Fact]
    public async Task WhatTheListenerChangedWhileTheImportWasOwedStaysTheirs()
    {
        // The first start's read ran out of time: the app ran on its defaults.
        var never = new TaskCompletionSource<WebStorage>();
        Assert.Equal(WebImportResult.TimedOut, await WebImport.RunAsync(data, _ => never.Task, TimeSpan.FromMilliseconds(50)));
        var settings = UiSettings.InFolder(data);
        // The app's own fallback, then the listener's choices: exclusive mode off, and crossfeed
        // on the DAC (one output's entry of the processing kept per output).
        settings.Put("device", "speakers", byUser: false);
        settings.Put("exclusive", false);
        var mine = new Dictionary<string, DspEntry> { ["dac"] = new() { Name = "DAC", Settings = DspSettings.Defaults with { Crossfeed = Crossfeed.Light } } };
        settings.Put("dspByDevice", mine, ModelJson.Default.DictionaryStringDspEntry);
        await settings.FlushAsync();

        // The next start's read works: the old settings go over the app's, not the listener's.
        var old = new Dictionary<string, DspEntry>
        {
            ["dac"] = new() { Name = "DAC", Settings = DspSettings.Defaults with { Crossfeed = Crossfeed.Medium } },
            ["usb"] = new() { Name = "USB", Settings = DspSettings.Defaults with { Crossfeed = Crossfeed.Strong } },
        };
        string oldDsp = JsonSerializer.Serialize(old, ModelJson.Default.DictionaryStringDspEntry);
        Assert.Equal(WebImportResult.Imported, await WebImport.RunAsync(data, Reads(("device", "\"dac\""), ("exclusive", "true"), ("fades", "false"), ("dspByDevice", oldDsp))));
        var saved = Saved();
        Assert.Equal("dac", saved["device"]!.GetValue<string>());
        Assert.False(saved["exclusive"]!.GetValue<bool>());
        Assert.False(saved["fades"]!.GetValue<bool>());
        var dsp = saved["dspByDevice"].Deserialize(ModelJson.Default.DictionaryStringDspEntry)!;
        Assert.Equal(Crossfeed.Light, dsp["dac"].Settings.Crossfeed);
        Assert.Equal(Crossfeed.Strong, dsp["usb"].Settings.Crossfeed);
        // Done: the note of what was changed goes with the counter.
        Assert.False(saved.ContainsKey(UiSettings.TouchedKey));
        Assert.False(File.Exists(Counter));
        // From now on nothing is noted.
        var later = UiSettings.InFolder(data);
        later.Put("fades", true);
        await later.FlushAsync();
        Assert.False(Saved().ContainsKey(UiSettings.TouchedKey));
    }

    [Fact]
    public async Task AReadPastTheTimeBoxIsTriedAgainUncounted()
    {
        var never = new TaskCompletionSource<WebStorage>();
        var watch = Stopwatch.StartNew();
        Assert.Equal(WebImportResult.TimedOut, await WebImport.RunAsync(data, _ => never.Task, TimeSpan.FromMilliseconds(200)));
        Assert.True(watch.Elapsed < TimeSpan.FromSeconds(5));
        // Owed, and nothing counted: a slow start never uses up the tries.
        Assert.Equal("0", File.ReadAllText(Counter));
        Assert.True(WebImport.Needed(data));
        for (int i = 0; i < WebImport.Tries + 2; i++)
        {
            Assert.Equal(WebImportResult.TimedOut, await WebImport.RunAsync(data, _ => never.Task, TimeSpan.FromMilliseconds(50)));
        }
        Assert.Equal("0", File.ReadAllText(Counter));
        // A reader that gives up as the time runs out is a time-out too, not a failure.
        Assert.Equal(WebImportResult.TimedOut, await WebImport.RunAsync(data, async cancel =>
        {
            await Task.Delay(Timeout.Infinite, cancel);
            return WebStorage.None;
        }, TimeSpan.FromMilliseconds(50)));
        Assert.Equal("0", File.ReadAllText(Counter));
        // A failure for good after time-outs counts from there; the time-outs left the count alone.
        Assert.Equal(WebImportResult.Failed, await WebImport.RunAsync(data, Fails));
        Assert.Equal("1", File.ReadAllText(Counter));
        Assert.Equal(WebImportResult.TimedOut, await WebImport.RunAsync(data, _ => never.Task, TimeSpan.FromMilliseconds(50)));
        Assert.Equal("1", File.ReadAllText(Counter));
        // Once the old profile is gone there is nothing to wait for: done.
        Assert.Equal(WebImportResult.NothingThere, await WebImport.RunAsync(data, _ => Task.FromResult(WebStorage.None)));
        Assert.False(WebImport.Needed(data));
    }

    [Fact]
    public void TheTimeBoxLeavesASlowWebView2Time() => Assert.InRange(WebImport.TimeBox, TimeSpan.FromSeconds(20), TimeSpan.FromSeconds(30));

    [Theory]
    [InlineData(0, 1)]
    [InlineData(1, 2)]
    [InlineData(2, null)]
    [InlineData(-4, 1)]
    public void TheTries(int before, int? after) => Assert.Equal(after, WebImport.AfterFailure(before));

    [Theory]
    [InlineData("2", 2)]
    [InlineData(" 1\n", 1)]
    [InlineData("x", 1)]
    [InlineData(null, 1)]
    public void TheCounter(string? text, int count) => Assert.Equal(count, WebImport.Count(text));
}

/// <summary>
/// The import against a real WebView2 profile, made here as the Tauri app's web UI would have
/// left it, and read by the debug app the way a first start reads it (a never-shown WebView2).
/// Skipped where the debug app isn't built or WebView2 isn't installed.
/// </summary>
public sealed class WebProfileTests
{
    private static string? DebugApp()
    {
        for (var dir = new DirectoryInfo(AppContext.BaseDirectory); dir is not null; dir = dir.Parent)
        {
            string exe = Path.Join(dir.FullName, "apps", "windows", "BitSpring.App", "bin", "x64", "Debug", "net10.0-windows10.0.26100.0", "BitSpring.exe");
            if (File.Exists(exe))
            {
                return exe;
            }
        }
        return null;
    }

    private static string Run(string exe, string folder, params string[] args)
    {
        using var process = Process.Start(new ProcessStartInfo(exe) { ArgumentList = { }, UseShellExecute = false }.With(args))!;
        if (!process.WaitForExit(TimeSpan.FromSeconds(90)))
        {
            process.Kill();
            Assert.Fail("the debug app didn't finish: " + string.Join(' ', args));
        }
        string result = Path.Join(folder, "result.txt");
        return File.Exists(result) ? File.ReadAllText(result) : "no result";
    }

    [Fact]
    public void TheOldWebUisSettingsAreReadFromItsProfile()
    {
        if (DebugApp() is not { } exe)
        {
            Assert.Skip("the debug app isn't built");
            return;
        }
        string root = Path.Join(Path.GetTempPath(), "bitspring-webprofile-" + Guid.NewGuid().ToString("N"));
        string local = Path.Join(root, "local");
        string profile = Path.Join(local, "EBWebView");
        Directory.CreateDirectory(root);
        try
        {
            string values = Path.Join(root, "values.json");
            File.WriteAllText(values, JsonSerializer.Serialize(new Dictionary<string, string>
            {
                ["fades"] = "false",
                ["crossfade"] = "4",
                ["language"] = "de",
                ["lib.view"] = "\"tracks\"",
                ["look"] = "\"glass\"",
                ["dspByDevice"] = """{"dac":{"name":"FiiO Q7","settings":{"upsampleKhz":192}}}""",
            }));
            string made = Run(exe, local, "--web-profile-make=" + local, "--web-values=" + values);
            if (made.StartsWith("error", StringComparison.Ordinal) && made.Contains("WebView2", StringComparison.OrdinalIgnoreCase) && !Directory.Exists(Path.Join(profile, "Default")))
            {
                Assert.Skip("no WebView2 here: " + made);
                return;
            }
            Assert.Equal("made 6", made);
            Assert.True(Directory.Exists(Path.Join(profile, "Default", "Local Storage")), "the profile has its localStorage");

            Assert.Equal("Imported", Run(exe, root, "--web-import-check=" + root));
            var settings = (JsonObject)JsonNode.Parse(File.ReadAllText(Path.Join(root, "data", UiSettings.FileName)))!;
            Assert.False(settings["fades"]!.GetValue<bool>());
            Assert.Equal(4, settings["crossfade"]!.GetValue<double>());
            Assert.Equal("de", settings["language"]!.GetValue<string>());
            Assert.Equal("tracks", settings["lib.view"]!.GetValue<string>());
            Assert.Null(settings["look"]);
            Assert.Equal(192, settings["dspByDevice"]!["dac"]!["settings"]!["upsampleKhz"]!.GetValue<double>());

            // Once only: a second start reads nothing.
            Assert.Equal("NotNeeded", Run(exe, root, "--web-import-check=" + root));
        }
        finally
        {
            try
            {
                Directory.Delete(root, recursive: true);
            }
            catch (IOException)
            {
                // (A browser process still ending holds a file a moment: the temporary folder keeps it.)
            }
        }
    }
}

internal static class StartInfoArgs
{
    public static ProcessStartInfo With(this ProcessStartInfo info, IEnumerable<string> args)
    {
        foreach (string a in args)
        {
            info.ArgumentList.Add(a);
        }
        return info;
    }
}

/// <summary>The website build's updates, over the stand-in core.</summary>
public sealed class UpdateStoreTests
{
    private static (UpdateStore Updates, FakeBackend Core, PlayerStore Player) Make(FakeUpdate update, TimeProvider? time = null)
    {
        var core = new FakeBackend(FakeScene.BitPerfect, new ManualTime()) { Update = update, AppVersion = "0.28.0" };
        var api = new PlayerApi(core);
        var player = new PlayerStore(api, new UiSettings(core.UiSettingsValues()), Texts.English, InlineDispatcher.Instance);
        return (new UpdateStore(api, player, InlineDispatcher.Instance, time), core, player);
    }

    [Fact]
    public async Task ABuildThatDoesntUpdateItselfShowsNothing()
    {
        var (u, _, _) = Make(FakeUpdate.None);
        await u.CheckAsync(manual: true);
        Assert.False(u.Enabled);
        Assert.False(u.NoticeShown);
        Assert.False(u.CheckOffered);
        Assert.False(u.ShowAgainOffered);
        Assert.Equal("", u.AboutStatus);
    }

    [Fact]
    public async Task ANewerVersionIsOfferedAndPutOff()
    {
        var (u, _, _) = Make(FakeUpdate.Available);
        await u.CheckAsync();
        Assert.True(u.Enabled);
        Assert.True(u.NoticeShown);
        Assert.Equal("Version 0.28.1 is available", u.AvailableLine);
        Assert.Equal("You have 0.28.0.", u.CurrentLine);
        Assert.Equal(["## What's new", "• Gapless playback across CUE sheets", "• Faster library scans on network folders", "• Fixes: the Enhancers key on high-contrast themes"], u.Notes);
        Assert.False(u.CheckOffered);
        Assert.Equal("Version 0.28.1 is available", u.AboutStatus);
        u.Later();
        Assert.False(u.NoticeShown);
        Assert.True(u.ShowAgainOffered);
        // A quiet check doesn't bring it back; Show the update, or a check by hand, does.
        await u.CheckAsync();
        Assert.False(u.NoticeShown);
        u.ShowAgain();
        Assert.True(u.NoticeShown);
        u.Later();
        await u.CheckAsync(manual: true);
        Assert.True(u.NoticeShown);
    }

    [Fact]
    public async Task ACheckByHandSaysWhenThereIsNothingNewer()
    {
        var (u, _, _) = Make(FakeUpdate.Latest);
        await u.CheckAsync();
        Assert.True(u.CheckOffered);
        Assert.False(u.UpToDate);
        Assert.Equal("", u.AboutStatus);
        Assert.Equal("Check for updates", u.CheckLabel);
        await u.CheckAsync(manual: true);
        Assert.True(u.UpToDate);
        Assert.Equal("You have the latest version.", u.AboutStatus);
        Assert.False(u.NoticeShown);
    }

    [Fact]
    public async Task AQuietCheckThatFailsSaysNothingOneByHandSaysWhy()
    {
        var (u, core, _) = Make(FakeUpdate.Latest);
        await u.CheckAsync();
        core.Refuse("update_check");
        await u.CheckAsync();
        Assert.Null(u.Error);
        Assert.True(u.Enabled);
        await u.CheckAsync(manual: true);
        Assert.Equal("update_check refused", u.Error);
        Assert.True(u.AboutStatusIsError);
    }

    [Fact]
    public async Task TheInstallSavesAndQuits()
    {
        var (u, core, _) = Make(FakeUpdate.Available);
        await u.CheckAsync();
        int quits = 0;
        u.ReadyToQuit += () => quits++;
        await u.InstallAsync();
        Assert.Equal(1, quits);
        Assert.False(u.Installing);
        Assert.Contains(core.Asked, a => a.Command == "update_install");
    }

    [Fact]
    public async Task AFailedInstallStaysAndSaysWhy()
    {
        var (u, core, _) = Make(FakeUpdate.Available);
        await u.CheckAsync();
        core.Refuse("update_install");
        int quits = 0;
        u.ReadyToQuit += () => quits++;
        await u.InstallAsync();
        Assert.Equal(0, quits);
        Assert.Equal("update_install refused", u.ErrorText);
        Assert.True(u.NoticeShown);
        Assert.True(u.Offering);
    }

    [Fact]
    public async Task TheProgressWhileInstalling()
    {
        var clock = new PeriodicClock();
        var (u, _, _) = Make(FakeUpdate.Installing, clock);
        await u.CheckAsync();
        _ = u.InstallAsync();
        Assert.True(u.Installing);
        Assert.True(u.ProgressUnknown);
        Assert.Equal("Downloading the update…", u.ProgressLine);
        clock.Advance(UpdateStore.ProgressEvery);
        await WaitFor(() => u.Progress is not null);
        Assert.Equal(42, u.ProgressPercent, 0.5);
        Assert.Equal("Downloading the update: 42%", u.ProgressLine);
        Assert.False(u.Offering);
    }

    [Fact]
    public async Task ClosingStopsTheProgress()
    {
        var clock = new PeriodicClock();
        var (u, core, _) = Make(FakeUpdate.Installing, clock);
        await u.CheckAsync();
        _ = u.InstallAsync();
        u.Stop();
        int asked = core.Asked.Count(c => c.Command == "update_progress");
        clock.Advance(UpdateStore.ProgressEvery * 4);
        await Task.Delay(50, TestContext.Current.CancellationToken);
        Assert.Equal(asked, core.Asked.Count(c => c.Command == "update_progress"));
        Assert.Null(u.Progress);
    }

    [Fact]
    public async Task ChecksAfterEightSecondsThenDaily()
    {
        var clock = new PeriodicClock();
        var (u, core, _) = Make(FakeUpdate.Latest, clock);
        using var checks = u.StartChecks();
        int Asked() => core.Asked.Count(a => a.Command == "update_check");
        clock.Advance(TimeSpan.FromSeconds(7));
        Assert.Equal(0, Asked());
        clock.Advance(TimeSpan.FromSeconds(1));
        await WaitFor(() => Asked() == 1);
        clock.Advance(TimeSpan.FromHours(23));
        Assert.Equal(1, Asked());
        clock.Advance(TimeSpan.FromHours(1));
        await WaitFor(() => Asked() == 2);
        clock.Advance(TimeSpan.FromDays(1));
        await WaitFor(() => Asked() == 3);
    }

    [Fact]
    public void ReleaseNotesAsPlainLines()
    {
        Assert.Empty(UpdateStore.PlainNotes(null));
        Assert.Empty(UpdateStore.PlainNotes(""));
        Assert.Equal(["• x is plain", "a b c"], UpdateStore.PlainNotes("  - **x** is plain\n\n a `b` c "));
        Assert.Equal(12, UpdateStore.PlainNotes(string.Join("\n", Enumerable.Range(1, 30).Select(i => $"* line {i}"))).Count);
    }

    private static async Task WaitFor(Func<bool> condition)
    {
        for (int i = 0; i < 200 && !condition(); i++)
        {
            await Task.Delay(10);
        }
        Assert.True(condition());
    }
}

/// <summary>A clock whose timers fire, periodic ones again and again, only when it is moved on.</summary>
internal sealed class PeriodicClock : TimeProvider
{
    private readonly List<Timer> timers = [];
    private TimeSpan now;

    public void Advance(TimeSpan by)
    {
        var end = now + by;
        while (true)
        {
            var next = timers.Where(t => t.Due is { } d && d <= end).MinBy(t => t.Due);
            if (next is null)
            {
                break;
            }
            now = next.Due!.Value;
            next.Due = next.Period is { } p ? now + p : null;
            next.Callback(next.State);
        }
        now = end;
    }

    public override ITimer CreateTimer(TimerCallback callback, object? state, TimeSpan dueTime, TimeSpan period)
    {
        var timer = new Timer(this, callback, state);
        timer.Change(dueTime, period);
        timers.Add(timer);
        return timer;
    }

    private sealed class Timer(PeriodicClock clock, TimerCallback callback, object? state) : ITimer
    {
        public TimeSpan? Due { get; set; }

        public TimeSpan? Period { get; set; }

        public TimerCallback Callback { get; } = callback;

        public object? State { get; } = state;

        public bool Change(TimeSpan dueTime, TimeSpan period)
        {
            Due = dueTime == Timeout.InfiniteTimeSpan ? null : clock.now + dueTime;
            Period = period == Timeout.InfiniteTimeSpan || period == TimeSpan.Zero ? null : period;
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

/// <summary>One BitSpring per build: who registers, how a second start's command line is read, what the running app does with it.</summary>
public sealed class SingleInstanceTests
{
    [Fact]
    public void EachBuildIsOneOfItsOwn()
    {
        Assert.Equal("BitSpring.app.bitspring.dev", SingleInstance.KeyFor(StartOptions.Parse([], AppBuild.Development)));
        Assert.Equal("BitSpring.dev.local.hifi", SingleInstance.KeyFor(StartOptions.Parse([], AppBuild.Website)));
        Assert.Equal("BitSpring.app.bitspring.player", SingleInstance.KeyFor(StartOptions.Parse(["--background"], AppBuild.Store)));
        // The development build on another build's folders is that data's one app.
        Assert.Equal("BitSpring.dev.local.hifi", SingleInstance.KeyFor(StartOptions.Parse(["--folders=website"], AppBuild.Development)));
    }

    [Theory]
    [InlineData("--fake")]
    [InlineData("--fake=empty")]
    [InlineData("--snapshot=x.png")]
    [InlineData("--snapshot-xaml=x.png")]
    [InlineData("--web-import-check=folder")]
    public void StartsThatTouchNoDataStayOnTheirOwn(string arg)
    {
        Assert.Null(SingleInstance.KeyFor(StartOptions.Parse([arg], AppBuild.Development)));
        Assert.Null(SingleInstance.KeyFor(StartOptions.Parse([arg], AppBuild.Website)));
    }

    [Theory]
    [InlineData("a b c", new[] { "a", "b", "c" })]
    [InlineData("  a\t\tb  ", new[] { "a", "b" })]
    [InlineData("\"C:\\Program Files\\x.exe\" \"D:\\My Music\\a.flac\"", new[] { "C:\\Program Files\\x.exe", "D:\\My Music\\a.flac" })]
    [InlineData("\"D:\\Music\\\\\" next", new[] { "D:\\Music\\", "next" })]
    [InlineData("a\\\\b \\\"q\\\" \"\"", new[] { "a\\\\b", "\"q\"", "" })]
    [InlineData("\"in \"\"quotes\"\" here\"", new[] { "in \"quotes\" here" })]
    [InlineData("ab\"c d\"e", new[] { "abc de" })]
    [InlineData("", new string[0])]
    public void ACommandLineSplitsAsWindowsSplitsIt(string commandLine, string[] args) =>
        Assert.Equal(args, SingleInstance.Arguments(commandLine));

    [Fact]
    public void ASecondStartHandsOverItsFilesAndFolders()
    {
        var asked = SingleInstance.Forwarded(
            "\"C:\\Users\\a\\AppData\\Local\\BitSpring\\BitSpring.exe\" \"D:\\My Music\\Frost.flac\" D:\\Albums --background \"relative.flac\" ..\\up.flac",
            AppBuild.Website);
        Assert.Equal(["D:\\My Music\\Frost.flac", "D:\\Albums"], asked.Paths);
        Assert.Equal(AppBuild.Website, asked.Channel);
        // A packaged app's activation may leave the program out.
        Assert.Equal(["D:\\Albums"], SingleInstance.Forwarded("D:\\Albums", AppBuild.Store).Paths);
        // Nothing but the program: the window only comes forward.
        Assert.Empty(SingleInstance.Forwarded("\"C:\\x\\BitSpring.exe\"", AppBuild.Website).Paths);
        Assert.Empty(SingleInstance.Forwarded("", AppBuild.Website).Paths);
        // The first start itself still resolves its own relative paths.
        Assert.Equal([Path.GetFullPath("relative.flac")], StartOptions.Parse(["relative.flac"], AppBuild.Website).Paths);
    }

    [Fact]
    public void AnAppOutOfSightStaysOutOfSight()
    {
        Assert.True(SingleInstance.BringsForward(StartOptions.Parse([], AppBuild.Website)));
        Assert.False(SingleInstance.BringsForward(StartOptions.Parse(["--background"], AppBuild.Website)));
    }
}