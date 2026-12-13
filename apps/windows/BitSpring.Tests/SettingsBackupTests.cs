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
        string text = SettingsBackup.Pack(Computer(), "0.30.2");
        var o = JsonNode.Parse(text)!.AsObject();
        Assert.Equal(["eq.json", "playlists.json", "ui-settings.json"], o["files"]!.AsObject().Select(f => f.Key).Order());
        Assert.Equal("bitspring-settings", (string?)o["format"]);
        Assert.Equal(1, (int?)o["version"]);
        Assert.DoesNotContain("network.json", text);
        Assert.DoesNotContain("x.flac", text);
        var back = SettingsBackup.Read(text)!;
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
        Assert.Equal(2, lists["folders"]!.AsArray().Count);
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
        Assert.Equal([@"D:\Music", "E:/Hi-Res", @"F:\", @"\\nas\music"], lists.Folders);
        Assert.Equal([@"D:\Music\Podcasts"], lists.Skipped);
        // A Mac's or a phone's backup: the library's folders here stay as they are.
        var phone = SettingsBackup.Read("""{"format":"bitspring-settings","version":1,"library":{"folders":["/storage/emulated/0"],"skipped":[]}}""")!;
        Assert.Null(phone.Folders);
        Assert.True(phone.IsEmpty);
        // An empty list is one: the backed-up computer had no folders.
        Assert.Equal([], SettingsBackup.Read("""{"format":"bitspring-settings","version":1,"library":{"folders":[]}}""")!.Folders!);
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
