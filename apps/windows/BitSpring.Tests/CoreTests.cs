using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using BitSpring.Core;
using BitSpring.Model;

namespace BitSpring.Tests;

// The Rust core through the C door of bitspring_windows.dll: it starts in a temporary folder,
// answers commands with the shapes apps/desktop/src/lib/api.ts describes, and sends its events
// to every subscriber.
//
// The core starts once per process, so every test here shares one (Core.Backend), and none
// depends on another's changes. Nothing here plays: no command that opens an audio output is
// called (the machine running the tests may be someone's listening room; list_devices only asks
// Windows what the outputs take), and the user's own folders are never touched
// (crates/windows/tests/door.rs keeps to the same rules).

/// <summary>The one core of the test run, in folders of its own under the temporary folder.</summary>
internal static class Core
{
    public static readonly string Root = Path.Join(Path.GetTempPath(), $"bitspring-core-tests-{Guid.NewGuid():N}");

    public static readonly CoreFolders Folders = new(Dir("data"), Dir("cache"), Dir("local"), Dir("documents"), Dir("downloads"));

    /// <summary>An empty music folder: adding it starts a scan, which the core announces.</summary>
    public static readonly string Music = Dir("music");

    private static readonly Lazy<RustBackend> Started = new(Start);

    public static RustBackend Backend => Started.Value;

    public static PlayerApi Api => new(Backend);

    private static string Dir(string name)
    {
        string path = Path.Join(Root, name);
        Directory.CreateDirectory(path);
        return path;
    }

    private static RustBackend Start()
    {
        // No window: the system media controls have nothing to bind to.
        var backend = RustBackend.Start(Folders, "9.8.7", hwnd: 0);
        AppDomain.CurrentDomain.ProcessExit += (_, _) =>
        {
            backend.Shutdown();
            try
            {
                Directory.Delete(Root, recursive: true);
            }
            catch (IOException)
            {
                // A file the core still holds: the temporary folder is the system's to clean.
            }
            catch (UnauthorizedAccessException)
            {
                // The same.
            }
        };
        return backend;
    }
}

public sealed class RustBackendTests
{
    private static CancellationToken Cancel => TestContext.Current.CancellationToken;

    [Fact]
    public async Task TheReadOnlyQueriesAnswerAndDecode()
    {
        var api = Core.Api;
        Assert.NotEmpty(await api.SystemLocalesAsync());
        var status = await api.StatusAsync();
        Assert.False(status.Active);
        Assert.Null(await api.NowPlayingAsync());
        // `search: false`: no looking for network players, only the outputs this machine has.
        var devices = await api.ListDevicesAsync(search: false);
        Assert.All(devices, d => Assert.NotEmpty(d.Uid));
        Assert.All(devices, d => Assert.False(d.Network));
        var marks = await api.MarksAsync();
        Assert.Empty(marks.Tracks);
        // No rip checked before, and none being read.
        Assert.Null(await api.RipCachedAsync([Path.Join(Core.Music, "none.flac")]));
        Assert.Null(await api.RipProgressAsync());
    }

    /// <summary>What the app notes as it goes down, the core hands over at the next start with the paths taken out (crash.rs).</summary>
    [Fact]
    public async Task TheAppsOwnCrashNoteIsReadByTheCore()
    {
        var api = Core.Api;
        CrashNotes.Append(Core.Folders.Data, CrashNotes.Compose("9.8.7", "Windows (10.0.26100.0), X64", "UI", "System.IO.IOException: no\n   at A.B() in C:\\Users\\Anna\\src\\A.cs:line 12\n   at C.D()", DateTimeOffset.UtcNow));
        string? report = await api.CrashReportAsync();
        Assert.NotNull(report);
        Assert.StartsWith("BitSpring 9.8.7 — error report", report);
        Assert.Contains("   at A.B() in <path>\n   at C.D()", report);
        Assert.DoesNotContain("Anna", report);
        await api.CrashDismissAsync();
        Assert.Null(await api.CrashReportAsync());
    }

    [Fact]
    public async Task AnUnknownCommandIsAnErrorOfCodeOther()
    {
        var e = await Assert.ThrowsAsync<CoreException>(() => Core.Backend.InvokeAsync("no_such_command"));
        Assert.Equal("other", e.Code);
        Assert.Contains("no_such_command", e.CoreMessage, StringComparison.Ordinal);
        Assert.Equal("other", PlayerApi.EngineErrorOf(e).Code);
    }

    [Fact]
    public async Task ArgumentsThatDontFitAreErrors()
    {
        var notJson = await Assert.ThrowsAsync<CoreException>(() => Core.Backend.InvokeAsync("status", "{not json"));
        Assert.Equal("other", notJson.Code);
        var missing = await Assert.ThrowsAsync<CoreException>(() => Core.Backend.InvokeAsync("set_queue", """{"index":0,"rev":0}"""));
        Assert.Equal("command set_queue missing required key paths", missing.CoreMessage);
    }

    [Fact]
    public async Task TenCallsAtOnceAllAnswer()
    {
        var calls = Enumerable.Range(0, 10).Select(i => Core.Backend.InvokeAsync(i % 2 == 0 ? "status" : "system_locales"));
        var answers = await Task.WhenAll(calls);
        Assert.Equal(10, answers.Length);
        Assert.All(answers, a => Assert.NotEmpty(a));
    }

    [Fact]
    public async Task ASecondStartIsAnErrorAndChangesNothing()
    {
        _ = Core.Backend;
        var e = Assert.Throws<CoreException>(() => RustBackend.Start(Core.Folders, "0.0.1"));
        Assert.Equal("other", e.Code);
        // The first start carries on, with its own version.
        var update = JsonNode.Parse(await Core.Backend.InvokeAsync("update_check"));
        Assert.Equal("9.8.7", (string?)update?["current"]);
    }

    [Fact]
    public async Task EverySubscriberGetsTheEventThroughTheCallback()
    {
        var first = new TaskCompletionSource<CoreEvent>(TaskCreationOptions.RunContinuationsAsynchronously);
        var second = new TaskCompletionSource<CoreEvent>(TaskCreationOptions.RunContinuationsAsynchronously);
        using var one = Core.Backend.Subscribe(e => { if (e.Name == "library") first.TrySetResult(e); });
        using var two = Core.Backend.Subscribe(e => { if (e.Name == "library") second.TrySetResult(e); });

        // A folder with nothing in it: the scan starts and ends, and says so with `library` events.
        await Core.Backend.InvokeAsync("library_add_folder", JsonSerializer.Serialize(new JsonObject { ["path"] = Core.Music }));

        var a = await first.Task.WaitAsync(TimeSpan.FromSeconds(10), Cancel);
        var b = await second.Task.WaitAsync(TimeSpan.FromSeconds(10), Cancel);
        Assert.Equal("null", a.PayloadJson);
        Assert.Equal("null", b.PayloadJson);
    }

    /// <summary>
    /// The core's own answers, read into the model's types and written back: every field the
    /// model has keeps its name and value, and none the core always sends is missing.
    /// </summary>
    [Fact]
    public async Task TheModelsTypesRoundTripTheCoresAnswers()
    {
        var status = await Core.Backend.InvokeAsync("status");
        var statusBack = RoundTrip(status, ModelJson.Default.Status);
        foreach (string key in new[] { "active", "position", "duration", "paused", "finished", "underruns", "buffering", "queueIndex", "nowRev", "advanceError", "crossfading" })
        {
            Assert.True(statusBack.ContainsKey(key), $"status: the model has no `{key}`");
        }

        var devices = await Core.Backend.InvokeAsync("list_devices", """{"search":false}""");
        var listed = JsonNode.Parse(devices)!.AsArray();
        var back = JsonSerializer.SerializeToNode(JsonSerializer.Deserialize(devices, ModelJson.Default.ListDevice), ModelJson.Default.ListDevice)!.AsArray();
        Assert.Equal(listed.Count, back.Count);
        for (int i = 0; i < listed.Count; i++)
        {
            AssertSameFields(listed[i]!.AsObject(), back[i]!.AsObject(), all: true);
        }

        RoundTrip(await Core.Backend.InvokeAsync("marks"), ModelJson.Default.Marks);
        RoundTrip(await Core.Backend.InvokeAsync("eq_state"), ModelJson.Default.EqState);
    }

    /// <summary>
    /// What the Enhancers panel, the output panel and the settings page ask: answered and read,
    /// nothing played. The phone remote is only asked how it stands (switched on, the core would
    /// listen on the network); no channel check (it sounds).
    /// </summary>
    [Fact]
    public async Task ThePanelsQueriesAnswerWithoutPlaying()
    {
        var api = Core.Api;
        var loudness = RoundTrip(await Core.Backend.InvokeAsync("loudness_status"), ModelJson.Default.LoudnessStatus);
        foreach (string key in new[] { "analysed", "tracks", "untagged" })
        {
            Assert.True(loudness.ContainsKey(key), $"loudness_status: the model has no `{key}`");
        }
        Assert.Null((await api.LoudnessStatusAsync()).Running);

        var remote = await api.RemoteStatusAsync();
        Assert.False(remote.Enabled);
        Assert.Null(remote.Url);
        RoundTrip(await Core.Backend.InvokeAsync("remote_status"), ModelJson.Default.RemoteStatus);

        // No update check in the native shell: the stores and the website's installer do it.
        var update = JsonNode.Parse(await Core.Backend.InvokeAsync("update_check"))!;
        Assert.False((bool)update["enabled"]!);
        Assert.Equal("9.8.7", (string?)update["current"]);

        // Windows' own outputs have no volume the core shows (the slider stays out).
        foreach (var d in await api.ListDevicesAsync(search: false))
        {
            Assert.Null(await api.OutputVolumeAsync(d.Uid));
        }

        // Processing for an output nothing plays on: kept, nothing restarted, no signal.
        string uid = (await api.ListDevicesAsync(search: false)).FirstOrDefault()?.Uid ?? "no-such-output";
        var settings = DspSettings.Defaults with { UpsampleKhz = 384, UpsampleFilter = UpsampleFilter.Linear, Crossfeed = Crossfeed.Light, DsdOut = 128, DsdOrder = 5 };
        var result = await api.SetDspAsync(uid, settings, dop: false);
        Assert.Null(result.Signal);
        Assert.Null(result.Convolution);
        await api.SetDspAsync(uid, DspSettings.Defaults, dop: false);
        Assert.False((await api.StatusAsync()).Active);
    }

    private static JsonObject RoundTrip<T>(byte[] answer, System.Text.Json.Serialization.Metadata.JsonTypeInfo<T> type)
    {
        var read = JsonSerializer.Deserialize(answer, type);
        Assert.NotNull(read);
        var written = JsonSerializer.SerializeToNode(read, type)!.AsObject();
        AssertSameFields(JsonNode.Parse(answer)!.AsObject(), written, all: false);
        // And read again, the same.
        Assert.True(JsonNode.DeepEquals(written, JsonSerializer.SerializeToNode(written.Deserialize(type)!, type)));
        return written;
    }

    /// <summary>
    /// Every field of <paramref name="core"/> the model wrote back has the core's value
    /// (numbers as numbers: the core writes 48000.0 where C# writes 48000). With
    /// <paramref name="all"/>, the model has every field the core sent.
    /// </summary>
    internal static void AssertSameFields(JsonObject core, JsonObject model, bool all)
    {
        foreach (var (key, value) in core)
        {
            if (!model.TryGetPropertyValue(key, out var ours))
            {
                Assert.False(all, $"the model has no `{key}`");
                continue;
            }
            Assert.True(JsonNode.DeepEquals(value, ours), $"`{key}`: the core sent {value?.ToJsonString()}, the model wrote {ours?.ToJsonString()}");
        }
    }
}

/// <summary>The answers' shapes as the Rust side writes them (serde, camelCase), read and written back.</summary>
public sealed class JsonTests
{
    [Fact]
    public void ATrackAsTheCoreSendsIt()
    {
        const string json = """
            {"path":"D:\\Music\\a.flac","title":"I. Allegro","artist":"Halvorsen Quartet","album":"Strings in Winter",
             "year":"2021","cover":null,"channels":2,"duration":251.2,"deviceName":"FiiO Q7","rev":3,
             "signal":{"sourceRate":44100,"sourceBits":16,"deviceRate":176400.0,"dacBits":32,"dacFloat":false,
               "integerMode":true,"exclusive":true,"transport":"Usb","resampled":true,"eq":null,"eqLinear":false,
               "convolution":null,"crossfeed":"medium","sourceLossy":false,"headroomDb":null,"headroomMeasured":false,
               "restoreFromHz":null,"levelDb":-3.5,"levelBasis":"album","levelLimited":false,"dsdRate":null,"dop":false,
               "dsdNote":null,"layout":"Stereo","downmix":null,"upsampleFilter":"linear","upsampleTaps":65536,
               "dsdOut":null,"dsdOutOrder":null,"dsdOutNote":null,"bitPerfect":false,"somethingNew":1}}
            """;
        var now = JsonSerializer.Deserialize(json, ModelJson.Default.NowPlaying)!;
        Assert.Equal(176400, now.Signal.DeviceRate);
        Assert.Equal(Crossfeed.Medium, now.Signal.Crossfeed);
        Assert.Equal(LevelBasis.Album, now.Signal.LevelBasis);
        Assert.Equal(UpsampleFilter.Linear, now.Signal.UpsampleFilter);
        Assert.Equal(3, now.Rev);
        var back = JsonSerializer.SerializeToNode(now, ModelJson.Default.NowPlaying)!.AsObject();
        var signal = JsonNode.Parse(json)!["signal"]!.AsObject();
        signal.Remove("somethingNew");
        RustBackendTests.AssertSameFields(signal, back["signal"]!.AsObject(), all: true);
        Assert.Equal("linear", (string?)back["signal"]!["upsampleFilter"]);
    }

    [Fact]
    public void AStatusWithAnErrorAndARemoteCommand()
    {
        var status = JsonSerializer.Deserialize(
            """{"active":false,"position":0,"duration":0,"paused":false,"finished":false,"underruns":0,"buffering":false,"buffered":0,"queueIndex":null,"nowRev":7,"crossfading":false,"advanceError":{"name":"b.flac","error":{"code":"openFailed","device":"FiiO Q7","detail":"gone"}}}""",
            ModelJson.Default.Status)!;
        Assert.Equal("openFailed", status.AdvanceError?.Error.Code);
        // (A part of a sentence: err.play puts it after a colon.)
        Assert.Equal("couldn't open FiiO Q7: gone", Texts.English.ErrorText(status.AdvanceError!.Error));

        var remote = JsonSerializer.Deserialize("""{"kind":"repeat","mode":"all"}""", ModelJson.Default.RemoteCommand)!;
        Assert.Equal(RepeatMode.All, remote.Mode);
    }

    [Fact]
    public void ProcessingSettingsAsTheWebUiWritesThem()
    {
        // What the web UI kept: some keys only; the rest are its defaults.
        var settings = JsonSerializer.Deserialize("""{"upsampleKhz":192,"upsampleFilter":"minimum"}""", ModelJson.Default.DspSettings)!;
        Assert.Equal(DspSettings.Defaults with { UpsampleKhz = 192, UpsampleFilter = UpsampleFilter.Minimum }, settings);
        var written = JsonSerializer.SerializeToNode(DspSettings.Defaults, ModelJson.Default.DspSettings)!.AsObject();
        Assert.Equal(
            ["upsampleKhz", "upsampleFilter", "upsampleTaps", "crossfeed", "convolution", "headroom", "restoreHighs", "level", "peakHeadroom", "dsdOut", "dsdOrder"],
            written.Select(p => p.Key));
        Assert.Null(written["upsampleKhz"]);
        Assert.True((bool?)written["headroom"]);
    }
}

public sealed class CoreExceptionTests
{
    [Fact]
    public void AnErrorObjectKeepsItsCodeAndFields()
    {
        var e = CoreException.FromJson("""{"code":"rateStuck","khz":96,"current":44.1}"""u8);
        Assert.Equal("rateStuck", e.Code);
        Assert.Null(e.CoreMessage);
        var fields = e.Read(ModelJson.Default.EngineError);
        Assert.Equal(96, fields?.Khz);
        Assert.Equal(44.1, fields?.Current);
        Assert.Null(fields?.Device);
    }

    [Fact]
    public void PlainTextIsCodeOther()
    {
        var e = CoreException.FromJson("\"the file is gone\""u8);
        Assert.Equal("other", e.Code);
        Assert.Equal("the file is gone", e.CoreMessage);
        // Kept as an error object.
        Assert.Equal("the file is gone", e.Read(ModelJson.Default.EngineError)?.Message);

        var garbage = CoreException.FromJson(Encoding.UTF8.GetBytes("not json"));
        Assert.Equal("other", garbage.Code);
        Assert.Equal("not json", garbage.CoreMessage);
    }
}

public sealed class CoreFoldersTests
{
    [Fact]
    public void TheWebsiteBuildsFoldersAreTheTauriApps()
    {
        var f = CoreFolders.From(CoreFolders.WebsiteIdentifier, @"C:\Users\someone\AppData\Roaming", @"C:\Users\someone\AppData\Local", @"C:\Users\someone\Documents", @"C:\Users\someone\Downloads");
        Assert.Equal(@"C:\Users\someone\AppData\Roaming\dev.local.hifi", f.Data);
        Assert.Equal(@"C:\Users\someone\AppData\Local\dev.local.hifi", f.Cache);
        Assert.Equal(f.Cache, f.LocalData);
        Assert.Equal(@"C:\Users\someone\Documents", f.Documents);
        Assert.Equal(@"C:\Users\someone\Downloads", f.Downloads);
    }

    [Fact]
    public void TheStoreBuildHasItsOwnIdentifier()
    {
        Assert.Equal("app.bitspring.player", CoreFolders.IdentifierOf(AppBuild.Store));
        var f = CoreFolders.From(CoreFolders.IdentifierOf(AppBuild.Store), @"C:\R", @"C:\L", null, null);
        Assert.Equal(@"C:\R\app.bitspring.player", f.Data);
        Assert.Null(f.Downloads);
    }

    [Fact]
    public void ThisMachinesFoldersAreFound()
    {
        // Only asked, not created: the user's own folders are not touched.
        var f = CoreFolders.Standard(AppBuild.Website);
        Assert.EndsWith(@"\dev.local.hifi", f.Data, StringComparison.Ordinal);
        Assert.NotNull(f.Downloads);
        Assert.True(Path.IsPathFullyQualified(f.Downloads));
    }

    [Fact]
    public void TheDevelopmentBuildKeepsOffTheTauriAppsData()
    {
        Assert.Equal("app.bitspring.dev", CoreFolders.IdentifierOf(AppBuild.Development));
        var dev = CoreFolders.Standard(AppBuild.Development);
        var website = CoreFolders.Standard(AppBuild.Website);
        var store = CoreFolders.Standard(AppBuild.Store);
        // The same known folders, its own folders in them.
        Assert.Equal(Path.GetDirectoryName(website.Data), Path.GetDirectoryName(dev.Data));
        Assert.Equal(Path.GetDirectoryName(website.Cache), Path.GetDirectoryName(dev.Cache));
        Assert.EndsWith(@"\app.bitspring.dev", dev.Data, StringComparison.Ordinal);
        Assert.EndsWith(@"\app.bitspring.dev", dev.Cache, StringComparison.Ordinal);
        string[] tauri = [website.Data, website.Cache, store.Data, store.Cache];
        Assert.DoesNotContain(dev.Data, tauri);
        Assert.DoesNotContain(dev.Cache, tauri);
    }
}
