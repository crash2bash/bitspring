using System.Text.Json.Nodes;
using BitSpring.App;
using BitSpring.Core;
using BitSpring.Model;

namespace BitSpring.Tests;

/// <summary>
/// Every setting in one file, and back on another computer or after a reinstall (Android's
/// SettingsBackupTest.kt, case for case, with this computer's folders).
/// </summary>
public sealed class SettingsBackupTests : IDisposable
{
    private readonly string root = Path.Join(Path.GetTempPath(), "bitspring-tests", "backup-" + Guid.NewGuid().ToString("N"));

    public void Dispose()
    {
        if (Directory.Exists(root))
        {
            Directory.Delete(root, recursive: true);
        }
    }

    /// <summary>A data folder as the app leaves it (on Windows the UI's settings are beside the core's stores).</summary>
    private string Computer()
    {
        string d = Path.Join(root, Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(d);
        Write(d, "ui-settings.json", """{"look":"glass","language":"ru","dspByDevice":{"usb:1":{"settings":{"headroom":true}}}}""");
        Write(d, "eq.json", """{"presets":[{"id":"a","name":"HD 600"}]}""");
        Write(d, "playlists.json", """[{"id":"p1","name":"Road","created":1,"updated":2,"entries":[]}]""");
        Write(d, "library.json", """{"folders":["D:\\Music","\\\\nas\\Hi-Res"],"tracks":[{"path":"D:\\Music\\x.flac"}],"skipped":["D:\\Music\\Podcasts"]}""");
        // Not in a backup: what holds sign-ins, and what the app measured.
        Write(d, "network.json", """{"smb":[{"host":"nas"}]}""");
        Write(d, "loudness.json", "{}");
        return d;
    }

    private static void Write(string dir, string name, string text) => File.WriteAllText(Path.Join(dir, name), text);

    private static string Read(string dir, string name) => File.ReadAllText(Path.Join(dir, name));

    private static bool Has(string dir, string name) => Path.Exists(Path.Join(dir, name));

    [Fact]
    public void ABackupHoldsTheSettingsNotTheSecretsNorTheIndex()
    {
        string d = Computer();
        string text = SettingsBackup.Pack(d, "0.30.2");
        var o = JsonNode.Parse(text)!.AsObject();
        Assert.Equal(["eq.json", "playlists.json", "ui-settings.json"], o["files"]!.AsObject().Select(f => f.Key).Order());
        Assert.Equal("bitspring-settings", (string?)o["format"]);
        Assert.Equal(1, (int?)o["version"]);
        Assert.DoesNotContain("network.json", text);
        Assert.DoesNotContain("x.flac", text);
        var back = SettingsBackup.Read(text, SettingsBackup.KnownHosts(d))!;
        Assert.Equal("0.30.2", back.App);
        Assert.Equal([@"D:\Music", @"\\nas\Hi-Res"], back.Folders);
        Assert.Equal([@"D:\Music\Podcasts"], back.Skipped);
    }

    [Fact]
    public void RestoringWaitsForTheNextStartThenPutsItAllInPlace()
    {
        string text = SettingsBackup.Pack(Computer(), "0.30.2");
        // A new computer: its own library index, no EQ yet.
        string fresh = Path.Join(root, "fresh");
        Directory.CreateDirectory(fresh);
        const string index = """{"folders":["C:\\Users\\me\\Music"],"tracks":[{"path":"C:\\y.flac"}],"bookmarks":{}}""";
        Write(fresh, "library.json", index);
        SettingsBackup.Stage(fresh, text);
        Assert.False(Has(fresh, "eq.json"));
        Assert.True(SettingsBackup.IsStaged(fresh));

        Assert.True(SettingsBackup.ApplyStaged(fresh));
        Assert.False(Has(fresh, SettingsBackup.Staged));
        Assert.Contains("HD 600", Read(fresh, "eq.json"));
        Assert.Contains("\"glass\"", Read(fresh, "ui-settings.json"));
        // (The playlists are a list, not an object.)
        Assert.Contains("\"Road\"", Read(fresh, "playlists.json"));
        // The folder lists wait for the core; the computer's own index isn't touched.
        Assert.Equal(index, Read(fresh, "library.json"));
        var lists = JsonNode.Parse(Read(fresh, SettingsBackup.LibraryRestore))!.AsObject();
        // (Not the share on a computer this one's library has never been to.)
        Assert.Equal([@"D:\Music"], lists["folders"]!.AsArray().Select(f => (string?)f));
        Assert.Equal(@"D:\Music\Podcasts", (string?)lists["skipped"]![0]);
        // Once only.
        Assert.False(SettingsBackup.ApplyStaged(fresh));
    }

    [Fact]
    public void WhatTheBackedUpComputerHadNoneOfGoes()
    {
        // Saved on a computer that never made a playlist, restored on one with playlists.
        string src = Computer();
        File.Delete(Path.Join(src, "playlists.json"));
        string text = SettingsBackup.Pack(src, "0.30.2");
        string dest = Computer();
        SettingsBackup.Stage(dest, text);
        SettingsBackup.ApplyStaged(dest);
        Assert.False(Has(dest, "playlists.json"));
        Assert.True(Has(dest, "eq.json"));
    }

    [Fact]
    public void AStoreThatCantBeReadFailsTheBackup()
    {
        string d = Computer();
        Write(d, "eq.json", "{broken");
        Assert.Throws<IOException>(() => SettingsBackup.Pack(d, "0.30.2"));
        Write(d, "eq.json", """{"presets":[{"id":"a"}]}""");
        Assert.Throws<IOException>(() => SettingsBackup.Pack(d, "0.30.2"));
    }

    [Fact]
    public void OtherFilesAreNotBackups()
    {
        Assert.Null(SettingsBackup.Read("""{"format":"hifi-eq","presets":[]}"""));
        Assert.Null(SettingsBackup.Read("not json"));
        Assert.Null(SettingsBackup.Read("[]"));
        Assert.Null(SettingsBackup.Read("""{"format":"bitspring-settings","version":99,"files":{}}"""));
        // A part of the wrong shape: nothing of it is taken.
        Assert.Null(SettingsBackup.Read("""{"format":"bitspring-settings","version":1,"files":{"playlists.json":{"lists":[]}}}"""));
        Assert.Null(SettingsBackup.Read("""{"format":"bitspring-settings","version":1,"files":{"ui-settings.json":[]}}"""));
        Assert.Null(SettingsBackup.Read("""{"format":"bitspring-settings","version":1,"library":{"folders":[1]}}"""));
        // A playlist or a preset its reader can't take.
        Assert.Null(SettingsBackup.Read("""{"format":"bitspring-settings","version":1,"files":{"playlists.json":[{}]}}"""));
        Assert.Null(SettingsBackup.Read("""{"format":"bitspring-settings","version":1,"files":{"playlists.json":[{"id":"p","name":"N","entries":[]}]}}"""));
        Assert.Null(SettingsBackup.Read("""{"format":"bitspring-settings","version":1,"files":{"eq.json":{"presets":[{"id":"a"}]}}}"""));
        // Files it doesn't know are left out (a newer app's, or put in by hand).
        var b = SettingsBackup.Read("""{"format":"bitspring-settings","version":1,"files":{"network.json":{"smb":[]},"eq.json":{"presets":[]}}}""");
        Assert.NotNull(b);
        Assert.Equal(["eq.json"], b.Files.Keys);
        Assert.Null(b.Folders);
        Assert.True(SettingsBackup.Read("""{"format":"bitspring-settings","version":1}""")!.IsEmpty);
    }

    [Fact]
    public void OnlyThisComputersFoldersAreTaken()
    {
        var lists = SettingsBackup.Read("""
            {"format":"bitspring-settings","version":1,"library":{
              "folders":["/","Music","C:","/Users/me/Music","D:\\Music","E:/Hi-Res","F:\\","\\\\nas\\music","\\\\nas","\\\\?\\C:\\x","D:\\Music\\..\\..","\\\\nas\\music\\..\\x"],
              "skipped":["/storage/emulated/0/Podcasts","D:\\Music\\Podcasts"]}}
            """)!;
        Assert.Equal([@"D:\Music", "E:/Hi-Res", @"F:\"], lists.Folders);
        // A share is taken where the library has one on that computer already.
        var known = SettingsBackup.Read("""
            {"format":"bitspring-settings","version":1,"library":{"folders":["\\\\NAS\\music","\\\\evil\\x"],"skipped":["\\\\evil\\y","\\\\nas\\music\\old"]}}
            """, new HashSet<string>(StringComparer.OrdinalIgnoreCase) { "nas" })!;
        Assert.Equal([@"\\NAS\music"], known.Folders);
        Assert.Equal([@"\\nas\music\old"], known.Skipped);
        // Only another computer's share: the library here stays as it is.
        Assert.Null(SettingsBackup.Read("""{"format":"bitspring-settings","version":1,"library":{"folders":["\\\\evil\\x"]}}""")!.Folders);
        Assert.Equal([@"D:\Music\Podcasts"], lists.Skipped);
        // A Mac's or a phone's backup: the library's folders here stay as they are.
        var phone = SettingsBackup.Read("""{"format":"bitspring-settings","version":1,"library":{"folders":["/storage/emulated/0"],"skipped":[]}}""")!;
        Assert.Null(phone.Folders);
        Assert.True(phone.IsEmpty);
        // An empty list is one: the backed-up computer had no folders.
        Assert.Equal([], SettingsBackup.Read("""{"format":"bitspring-settings","version":1,"library":{"folders":[]}}""")!.Folders!);
    }

    [Fact]
    public void TheLibrarysOwnSharesAreTheKnownComputers()
    {
        string d = Path.Join(root, "known");
        Directory.CreateDirectory(d);
        Assert.Empty(SettingsBackup.KnownHosts(d));
        Write(d, "library.json", """{"folders":["D:\\Music","\\\\NAS\\music","\\\\?\\UNC\\x\\y"],"skipped":["\\\\box2\\a"],"tracks":[]}""");
        var hosts = SettingsBackup.KnownHosts(d);
        Assert.Equal(["box2", "nas"], hosts.Select(h => h.ToLowerInvariant()).Order());
        Assert.Contains("Nas", hosts);
    }

    [Fact]
    public void NetworkPathsInTheSettingsAreLeftOutUnlessTheLibraryKnowsTheComputer()
    {
        string backup = """
            {"format":"bitspring-settings","version":1,"files":{"ui-settings.json":{
              "language":"ru",
              "lib.folder":"\\\\evil\\share\\Music",
              "playedFrom":"folder\t\\\\evil\\share",
              "other":"//evil/share/x",
              "url":"file://evil/share/x",
              "nt":"\\??\\UNC\\evil\\share\\x",
              "ntSlash":"/??/UNC/evil/share/x",
              "spaced":"  \\\\evil\\share",
              "url4":"file:////evil/share/x",
              "driveUrl":"file:///D:/IR/room.wav",
              "device":"{0.0.0.00000000}.{6f3a1d52}",
              "list":["C:\\a.wav","\\\\.\\pipe\\x","\\\\?\\C:\\b.wav"],
              "dspByDevice":{
                "usb:1":{"name":"Q7","settings":{"convolution":"\\\\evil\\ir\\room.wav","headroom":true}},
                "usb:2":{"name":"DAC","settings":{"convolution":"D:\\IR\\room.wav"}},
                "usb:3":{"name":"NAS","settings":{"convolution":"\\\\nas\\ir\\hall.wav"}}}}}}
            """;
        var ui = SettingsBackup.Read(backup, new HashSet<string>(StringComparer.OrdinalIgnoreCase) { "nas" })!.Files["ui-settings.json"]!.AsObject();
        Assert.Equal("ru", (string?)ui["language"]);
        Assert.False(ui.ContainsKey("lib.folder"));
        Assert.False(ui.ContainsKey("playedFrom"));
        Assert.False(ui.ContainsKey("other"));
        Assert.False(ui.ContainsKey("url"));
        // (The NT form .NET passes on as it is, spaces before a share, a share's file URL.)
        Assert.False(ui.ContainsKey("nt"));
        Assert.False(ui.ContainsKey("ntSlash"));
        Assert.False(ui.ContainsKey("spaced"));
        Assert.False(ui.ContainsKey("url4"));
        Assert.Equal("file:///D:/IR/room.wav", (string?)ui["driveUrl"]);
        Assert.Equal("{0.0.0.00000000}.{6f3a1d52}", (string?)ui["device"]);
        Assert.Equal([@"C:\a.wav"], ui["list"]!.AsArray().Select(v => (string?)v));
        var dsp = ui["dspByDevice"]!.AsObject();
        Assert.False(dsp["usb:1"]!["settings"]!.AsObject().ContainsKey("convolution"));
        Assert.True((bool)dsp["usb:1"]!["settings"]!["headroom"]!);
        Assert.Equal(@"D:\IR\room.wav", (string?)dsp["usb:2"]!["settings"]!["convolution"]);
        Assert.Equal(@"\\nas\ir\hall.wav", (string?)dsp["usb:3"]!["settings"]!["convolution"]);
    }

    [Fact]
    public void ARestoreTakesSharesOnlyOnTheComputersTheLibraryHasNow()
    {
        string src = Computer();
        Write(src, "ui-settings.json", """{"lib.folder":"\\\\nas\\Hi-Res","dspByDevice":{"usb:1":{"settings":{"convolution":"\\\\evil\\ir.wav"}}}}""");
        string text = SettingsBackup.Pack(src, "0.30.2");
        // This PC's library has a folder on the NAS already (Computer()), none on "evil".
        string d = Computer();
        SettingsBackup.Stage(d, text);
        Assert.True(SettingsBackup.ApplyStaged(d));
        string ui = Read(d, "ui-settings.json");
        Assert.Contains("nas", ui);
        Assert.DoesNotContain("evil", ui);
        Assert.Contains("nas", Read(d, SettingsBackup.LibraryRestore));
    }

    [Fact]
    public async Task SavingOverABackupReplacesItWholeOrNotAtAll()
    {
        string d = Path.Join(root, "saved");
        Directory.CreateDirectory(d);
        string file = Path.Join(d, "BitSpring settings.json");
        await SettingsBackup.WriteFileAsync(file, "first", TestContext.Current.CancellationToken);
        await SettingsBackup.WriteFileAsync(file, "second", TestContext.Current.CancellationToken);
        Assert.Equal("second", File.ReadAllText(file));
        Assert.Equal(["BitSpring settings.json"], Directory.GetFiles(d).Select(Path.GetFileName));
        // A write that can't be done (cancelled here, as a full disk would stop it) leaves the backup there.
        using var cancelled = new CancellationTokenSource();
        cancelled.Cancel();
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => SettingsBackup.WriteFileAsync(file, "third", cancelled.Token));
        Assert.Equal("second", File.ReadAllText(file));
        Assert.Single(Directory.GetFiles(d));
    }

    [Fact]
    public void ARestoreNeverLeavesTheOldWebSettingsAnImportToDo()
    {
        // Saved where the app's settings were never written; restored where an import is owed.
        string src = Computer();
        File.Delete(Path.Join(src, "ui-settings.json"));
        string text = SettingsBackup.Pack(src, "0.30.2");
        string d = Computer();
        Write(d, WebImport.CounterFile, "1");
        Assert.True(WebImport.Needed(d));
        SettingsBackup.Stage(d, text);
        Assert.True(SettingsBackup.ApplyStaged(d));
        Assert.Equal("{}", Read(d, "ui-settings.json"));
        Assert.False(Has(d, WebImport.CounterFile));
        Assert.False(WebImport.Needed(d));

        // Settings of its own, with what an owed import had noted: the import is done with too.
        Write(src, "ui-settings.json", """{"language":"ru","import.touched":{"language":true}}""");
        text = SettingsBackup.Pack(src, "0.30.2");
        Write(d, WebImport.CounterFile, "0");
        SettingsBackup.Stage(d, text);
        Assert.True(SettingsBackup.ApplyStaged(d));
        Assert.Equal("""{"language":"ru"}""", Read(d, "ui-settings.json"));
        Assert.False(WebImport.Needed(d));
    }

    [Fact]
    public void ARestoreThatFailsKeepsAnImportOwed()
    {
        string d = Computer();
        Write(d, WebImport.CounterFile, "1");
        SettingsBackup.Stage(d, SettingsBackup.Pack(Computer(), "0.30.2"));
        Directory.CreateDirectory(Path.Join(d, "playlists.json.restore-tmp"));
        Assert.ThrowsAny<IOException>(() => SettingsBackup.ApplyStaged(d));
        Assert.Equal("1", Read(d, WebImport.CounterFile));
    }

    [Fact]
    public void ARestoreThatCantBeWrittenWholeChangesNothing()
    {
        string src = Computer();
        Write(src, "eq.json", """{"presets":[{"id":"b","name":"HE-1"}]}""");
        string text = SettingsBackup.Pack(src, "0.30.2");
        string d = Computer();
        string eq = Read(d, "eq.json");
        string playlists = Read(d, "playlists.json");
        SettingsBackup.Stage(d, text);
        // The playlists can't be written (as on a full disk): the EQ, written before them, isn't put in place either.
        Directory.CreateDirectory(Path.Join(d, "playlists.json.restore-tmp"));
        Assert.ThrowsAny<IOException>(() => SettingsBackup.ApplyStaged(d));
        Assert.Equal(eq, Read(d, "eq.json"));
        Assert.Equal(playlists, Read(d, "playlists.json"));
        Assert.False(Has(d, "eq.json.restore-tmp"));
        Assert.False(Has(d, SettingsBackup.LibraryRestore));
        // Not tried again at the next start, over what is changed meanwhile.
        Assert.False(Has(d, SettingsBackup.Staged));
    }

    [Fact]
    public void ARestoreThatStopsHalfWayInPlacePutsBackWhatWasThere()
    {
        string src = Computer();
        Write(src, "eq.json", """{"presets":[{"id":"b","name":"HE-1"}]}""");
        string text = SettingsBackup.Pack(src, "0.30.2");
        string d = Computer();
        string ui = Read(d, "ui-settings.json");
        string eq = Read(d, "eq.json");
        string playlists = Read(d, "playlists.json");
        SettingsBackup.Stage(d, text);
        // The settings and the EQ go aside, then the playlists can't: what went aside comes back.
        Directory.CreateDirectory(Path.Join(d, "playlists.json.restore-old", "x"));
        Assert.ThrowsAny<IOException>(() => SettingsBackup.ApplyStaged(d));
        Assert.Equal(ui, Read(d, "ui-settings.json"));
        Assert.Equal(eq, Read(d, "eq.json"));
        Assert.Equal(playlists, Read(d, "playlists.json"));
        Assert.False(Has(d, "eq.json.restore-tmp"));
        Assert.False(Has(d, "eq.json.restore-old"));
        Assert.False(Has(d, SettingsBackup.LibraryRestore));
    }

    [Fact]
    public void SettingsTooBigAreRefusedBeforeTheyAreRead()
    {
        string d = Computer();
        using (var big = File.OpenWrite(Path.Join(d, "playlists.json")))
        {
            big.SetLength(SettingsBackup.MaxBytes + 1);
        }
        var e = Assert.Throws<IOException>(() => SettingsBackup.Pack(d, "0.30.2"));
        Assert.Contains("too big", e.Message);
    }

    [Fact]
    public async Task AFileTooBigIsRefusedAsItIsRead()
    {
        using var big = new MemoryStream(new byte[SettingsBackup.MaxBytes + 1]);
        var e = await Assert.ThrowsAsync<IOException>(() => SettingsBackup.ReadTextAsync(big, TestContext.Current.CancellationToken));
        Assert.Contains("too big", e.Message);
        using var small = new MemoryStream("{}"u8.ToArray());
        Assert.Equal("{}", await SettingsBackup.ReadTextAsync(small, TestContext.Current.CancellationToken));
    }

    [Fact]
    public void ADamagedStagedFileChangesNothing()
    {
        string d = Computer();
        string before = Read(d, "eq.json");
        Write(d, SettingsBackup.Staged, "{broken");
        Assert.False(SettingsBackup.ApplyStaged(d));
        Assert.Equal(before, Read(d, "eq.json"));
        Assert.False(Has(d, SettingsBackup.Staged));
        Assert.False(Has(d, SettingsBackup.LibraryRestore));
    }

    // MARK: The settings page

    private SettingsStore Page(FakeBackend core, string? data, out PlayerStore player)
    {
        var settings = new UiSettings(core.UiSettingsValues());
        var api = new PlayerApi(core);
        player = new PlayerStore(api, settings, Texts.English, InlineDispatcher.Instance);
        return new SettingsStore(player, api, settings, Texts.Dictionaries, ["en"], "0.30.2") { DataFolder = data };
    }

    [Fact]
    public async Task SavingWritesWhatARestoreReads()
    {
        string d = Computer();
        var page = Page(new FakeBackend(FakeScene.BitPerfect, new ManualTime()), d, out _);
        string? saved = null;
        await page.SaveBackupAsync(text =>
        {
            saved = text;
            return Task.FromResult("BitSpring settings.json");
        });
        Assert.Equal("Saved: BitSpring settings.json", page.BackupNote);
        Assert.False(page.BackupNoteFailed);
        Assert.Equal("0.30.2", SettingsBackup.Read(saved!)!.App);
        Assert.Equal("BitSpring settings 2026-12-13", SettingsStore.BackupFileName(new DateTime(2026, 12, 13)));
    }

    [Fact]
    public async Task ABackupThatCantBeMadeSaysWhy()
    {
        string d = Computer();
        Write(d, "eq.json", "{broken");
        var page = Page(new FakeBackend(FakeScene.BitPerfect, new ManualTime()), d, out _);
        bool written = false;
        await page.SaveBackupAsync(_ =>
        {
            written = true;
            return Task.FromResult("x");
        });
        Assert.False(written);
        Assert.True(page.BackupNoteFailed);
        Assert.StartsWith("Couldn't do it: ", page.BackupNote);
    }

    [Fact]
    public async Task RestoringAsksThenStagesAndStartsAgain()
    {
        string text = SettingsBackup.Pack(Computer(), "0.29.0");
        string d = Computer();
        var page = Page(new FakeBackend(FakeScene.BitPerfect, new ManualTime()), d, out _);
        int restarts = 0;
        page.RestartAsked += () => restarts++;

        await page.OpenBackupAsync(() => Task.FromResult(text));
        Assert.Equal("Replace the current settings with the ones saved by BitSpring 0.29.0? The app starts again.", page.BackupQuestion);
        // Nothing changed till the yes; a no leaves it all.
        Assert.False(SettingsBackup.IsStaged(d));
        page.CancelRestore();
        Assert.Null(page.BackupQuestion);
        await page.ConfirmRestoreAsync();
        Assert.False(SettingsBackup.IsStaged(d));
        Assert.Equal(0, restarts);

        await page.OpenBackupAsync(() => Task.FromResult(text));
        await page.ConfirmRestoreAsync();
        Assert.True(SettingsBackup.IsStaged(d));
        Assert.Equal(1, restarts);
        Assert.Null(page.BackupQuestion);
    }

    [Fact]
    public async Task AFileThatIsntABackupOrThatTheCoreWouldntReadIsRefused()
    {
        string d = Computer();
        var page = Page(new FakeBackend(FakeScene.BitPerfect, new ManualTime()), d, out _);
        await page.OpenBackupAsync(() => Task.FromResult("""{"format":"hifi-eq","presets":[]}"""));
        Assert.Equal("This file is not a BitSpring settings backup.", page.BackupNote);
        Assert.True(page.BackupNoteFailed);
        Assert.Null(page.BackupQuestion);
        // Of the right shape, but a preset's bands the core's reader can't take.
        await page.OpenBackupAsync(() => Task.FromResult("""{"format":"bitspring-settings","version":1,"files":{"eq.json":{"presets":[{"id":"a","name":"A","bands":7}]}}}"""));
        Assert.Equal("This file is not a BitSpring settings backup.", page.BackupNote);
        // Nothing in it.
        await page.OpenBackupAsync(() => Task.FromResult("""{"format":"bitspring-settings","version":1}"""));
        Assert.Null(page.BackupQuestion);
        Assert.False(SettingsBackup.IsStaged(d));
    }

    [Fact]
    public async Task WithoutADataFolderNothingIsSavedOrStaged()
    {
        var page = Page(new FakeBackend(FakeScene.BitPerfect, new ManualTime()), null, out _);
        await page.SaveBackupAsync(_ => Task.FromResult("x"));
        Assert.True(page.BackupNoteFailed);
        page.RestoreWaits();
        Assert.Equal("The settings are restored the next time BitSpring starts.", page.BackupNote);
    }

    // MARK: Starting again

    [Fact]
    public void StartingAgainKeepsTheStartsOptionsAndWaitsForThisOne()
    {
        IReadOnlyList<string> started = ["--folders=website", @"C:\Music\a.flac", "--open=settings", "--background", "--after=12", "--scroll=end"];
        var again = SingleInstance.RestartArguments(started, 4321);
        Assert.Equal(["--folders=website", "--background", "--after=4321"], again);
        var options = StartOptions.Parse(again, AppBuild.Development);
        Assert.Equal(4321, options.After);
        Assert.Empty(options.Paths);
        Assert.Null(StartOptions.Parse(["--after=x"], AppBuild.Development).After);
        Assert.Null(StartOptions.Parse([], AppBuild.Development).After);
    }
}
