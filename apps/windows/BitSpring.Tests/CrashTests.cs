using BitSpring.Model;

namespace BitSpring.Tests;

// The report of an earlier run's error: the notice over the stand-in core, and the app's own note
// of what brought it down (in the core's file and form: crash.rs).

public sealed class CrashNoticeTests
{
    private static async Task<(FakeBackend Core, PlayerStore Player, CrashStore Crashes)> Started(FakeScene scene)
    {
        var core = new FakeBackend(scene, new ManualTime());
        var api = new PlayerApi(core);
        var player = new PlayerStore(api, new UiSettings(core.UiSettingsValues()), Texts.English, InlineDispatcher.Instance);
        var crashes = new CrashStore(api, player, InlineDispatcher.Instance);
        await crashes.LoadAsync();
        return (core, player, crashes);
    }

    [Fact]
    public async Task NothingToSayOnMostStarts()
    {
        var (_, _, crashes) = await Started(FakeScene.BitPerfect);
        Assert.False(crashes.HasReport);
        Assert.Equal("", crashes.Report);
    }

    [Fact]
    public async Task TheReportShownCopiedAndDeleted()
    {
        var (core, player, crashes) = await Started(FakeScene.Crash);
        Assert.True(crashes.HasReport);
        Assert.StartsWith("BitSpring 0.30.3 — error report\nTime: ", crashes.Report.ReplaceLineEndings("\n"));
        Assert.False(crashes.Shown);
        Assert.Equal("Show the report", crashes.ShowLabel);
        crashes.ToggleShown();
        Assert.True(crashes.Shown);
        Assert.Equal("Hide the report", crashes.ShowLabel);

        string? clipboard = null;
        Assert.Equal("Copy", crashes.CopyLabel);
        crashes.Copy(text => clipboard = text);
        Assert.Equal(crashes.Report, clipboard);
        Assert.Equal("Copied to the clipboard", crashes.CopyLabel);
        player.Strings = Texts.Russian;
        Assert.Equal(Texts.Russian.T("eq.copied"), crashes.CopyLabel);

        await crashes.DismissAsync();
        Assert.False(crashes.HasReport);
        Assert.False(crashes.Shown);
        Assert.Equal(1, core.Asked.Count(a => a.Command == "crash_dismiss"));
        // Gone for the next start too.
        Assert.Null(await new PlayerApi(core).CrashReportAsync());
    }

    [Fact]
    public async Task AClipboardThatRefusesLeavesTheTextToSelect()
    {
        var (_, _, crashes) = await Started(FakeScene.Crash);
        crashes.Copy(_ => throw new InvalidOperationException("the clipboard is open elsewhere"));
        Assert.False(crashes.Copied);
        Assert.True(crashes.Shown);
    }

    [Fact]
    public void EveryLanguageHasItsWords()
    {
        foreach (var locale in UiLocale.All)
        {
            var s = Texts.In(locale.Code);
            foreach (string key in (string[])["crash.title", "crash.sub", "crash.show", "crash.hide", "crash.copy", "crash.github", "crash.delete", "eq.copied"])
            {
                Assert.True(s.Has(key), $"{locale.Code}: {key}");
            }
        }
    }
}

public sealed class CrashNotesTests : IDisposable
{
    private readonly string folder = Path.Join(Path.GetTempPath(), "bitspring-crash-" + Guid.NewGuid().ToString("N"));

    private string File => Path.Join(folder, CrashNotes.FileName);

    public void Dispose()
    {
        if (Directory.Exists(folder))
        {
            Directory.Delete(folder, recursive: true);
        }
    }

    [Fact]
    public void AReportReadsAsTheCores()
    {
        var when = new DateTimeOffset(2026, 11, 18, 14, 40, 0, TimeSpan.FromHours(2));
        string text = CrashNotes.Compose("0.30.3", "Windows (10.0.26100.0), X64", "UI", "System.InvalidOperationException: no\r\n   at A.B()\r\n", when);
        Assert.Equal(
            "BitSpring 0.30.3 — error report\nTime: 2026-11-18 12:40 UTC\nSystem: Windows (10.0.26100.0), X64\nThread: UI\nError (Windows app):\nSystem.InvalidOperationException: no\n   at A.B()",
            text);
        // The longest is cut: a report is to be read and pasted.
        Assert.True(CrashNotes.Compose("1", "W", "UI", new string('x', 20_000), when).Length < 6_200);
    }

    /// <summary>The core's own examples (crash.rs), and .NET's stack.</summary>
    [Theory]
    [InlineData("can't open /Users/anna/Music/Björk/Homogenic/01 Hunter.flac: No such file", "can't open <path>")]
    [InlineData("Could not find file 'C:\\Users\\Anna\\Music\\a b.flac'.", "Could not find file '<path>'.")]
    [InlineData("D:/Music/x.flac", "<path>")]
    [InlineData("GET https://streaming.example/track?token=abc123 → 403", "GET <path>")]
    [InlineData("\\\\nas\\music\\x.flac", "<path>")]
    [InlineData("   at A.B() in C:\\Users\\Anna\\src\\A.cs:line 12\n   at C.D()", "   at A.B() in <path>\n   at C.D()")]
    [InlineData("rate 44.1/48 kHz and/or 16/24 bit, ratio 3:2, time 12:40", "rate 44.1/48 kHz and/or 16/24 bit, ratio 3:2, time 12:40")]
    [InlineData("can't open <path>", "can't open <path>")]
    public void NoPathOrAddressIsWritten(string error, string clean)
    {
        Assert.Equal(clean, CrashNotes.Scrub(error));
        Assert.EndsWith(clean, CrashNotes.Compose("1", "W", "UI", "x " + error, DateTimeOffset.UtcNow));
    }

    [Fact]
    public void TheyGoIntoTheCoresFileOneAfterAnother()
    {
        CrashNotes.Append(folder, "first");
        CrashNotes.Append(folder, "second");
        Assert.Equal("first\n----\nsecond\n----\n", System.IO.File.ReadAllText(File));
        // (No mark at the file's start: the core reads it as plain UTF-8.)
        Assert.Equal((byte)'f', System.IO.File.ReadAllBytes(File)[0]);
        // A crash loop mustn't fill the disk: past 64 KB the file starts over.
        CrashNotes.Append(folder, new string('x', 70_000));
        CrashNotes.Append(folder, "last");
        Assert.Equal("last\n----\n", System.IO.File.ReadAllText(File));
    }

    [Fact]
    public void WhatEndsTheRunIsNotedOnce()
    {
        var error = new InvalidOperationException("the first");
        CrashNotes.Note(folder, "0.30.3", "Windows", "UI", error);
        // (Windows tells of the same exception in two places.)
        CrashNotes.Note(folder, "0.30.3", "Windows", "unnamed", error);
        string text = System.IO.File.ReadAllText(File);
        Assert.Contains("Error (Windows app):\nSystem.InvalidOperationException: the first", text);
        Assert.Equal(text.IndexOf("BitSpring", StringComparison.Ordinal), text.LastIndexOf("BitSpring 0", StringComparison.Ordinal));
    }
}
