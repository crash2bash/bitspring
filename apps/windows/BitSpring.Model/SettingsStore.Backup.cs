using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

// The settings page's Backup group (Android's BackupRows.kt): save every setting to a file the
// listener picks, and bring them back from one, which replaces the current ones and starts the
// app again (SettingsBackup). The system's file pickers are the page's: it hands in what writes
// the file and what reads it.
public sealed partial class SettingsStore
{
    /// <summary>A backup read and waiting for the listener's yes: its text and the version that saved it.</summary>
    private (string Text, string App)? pendingBackup;

    /// <summary>What the last save or read said, as a key and its one value (worded in the language of the moment): a name saved to, or why it failed.</summary>
    private (string Key, string Value)? backupNote;

    /// <summary>
    /// The core's data folder, where the settings are read from and a restore waits for the next
    /// start; null: there is none (the stand-in, a snapshot), and a save or a restore says it
    /// couldn't be done.
    /// </summary>
    public string? DataFolder { get; init; }

    /// <summary>What goes to the disk before a backup is packed, besides the UI's settings (the playlists' writes on their way).</summary>
    public Func<Task>? BeforeBackup { get; init; }

    /// <summary>What the last save or read said; null: nothing to say.</summary>
    [ObservableProperty]
    public partial string? BackupNote { get; private set; }

    /// <summary><see cref="BackupNote"/> says something failed (not a backup, or why it couldn't be done).</summary>
    [ObservableProperty]
    public partial bool BackupNoteFailed { get; private set; }

    /// <summary>A backup is read and waits for the yes: the question, naming the version that saved it.</summary>
    [ObservableProperty]
    public partial string? BackupQuestion { get; private set; }

    /// <summary>The restore is staged: the app is to start again now, to put it in place before anything reads the settings.</summary>
    public event Action? RestartAsked;

    /// <summary>The name the save dialog suggests: "BitSpring settings 2026-12-13".</summary>
    public static string BackupFileName(DateTime today) =>
        $"BitSpring settings {today.ToString("yyyy-MM-dd", System.Globalization.CultureInfo.InvariantCulture)}";

    private void RefreshBackup(Strings s)
    {
        BackupNote = backupNote switch
        {
            ("settings.backupSaved", var name) => s.T("settings.backupSaved", ("name", name)),
            ("settings.backupFailed", var detail) => s.T("settings.backupFailed", ("detail", detail)),
            (var key, _) => s.T(key),
            null => null,
        };
        BackupNoteFailed = backupNote is ("settings.backupFailed" or "settings.backupNotOne", _);
        BackupQuestion = pendingBackup is (_, var app) ? s.T("settings.backupConfirm", ("version", app.Length == 0 ? "?" : app)) : null;
    }

    private void Say(string? key, string value = "")
    {
        backupNote = key is null ? null : (key, value);
        RefreshBackup(player.Strings);
    }

    /// <summary>
    /// Every setting into one file: packed from the data folder, checked as a restore will check
    /// it (a backup that couldn't be restored isn't one), then handed to <paramref name="write"/>
    /// (the save dialog's file), which answers the name it was saved as.
    /// </summary>
    public async Task SaveBackupAsync(Func<string, Task<string>> write)
    {
        pendingBackup = null;
        Say(null);
        try
        {
            string dir = DataFolder ?? throw new IOException("no settings folder");
            // (The UI's own settings on the disk first: the last change is in the backup.)
            await settings.FlushAsync();
            if (BeforeBackup is { } before)
            {
                await before();
            }
            string version = Version;
            // (Off the UI thread: a store can be megabytes of JSON.)
            var (text, back) = await Task.Run(() =>
            {
                string packed = SettingsBackup.Pack(dir, version);
                return (packed, SettingsBackup.Read(packed, SettingsBackup.KnownHosts(dir)));
            });
            if (back is null || !await BackupReadsAsync(back))
            {
                throw new IOException("the settings don't read back");
            }
            Say("settings.backupSaved", await write(text));
        }
        catch (Exception e)
        {
            Say("settings.backupFailed", e.Message);
        }
    }

    /// <summary>
    /// A backup file to restore: its text from <paramref name="read"/> (the open dialog's file),
    /// checked, and if it is one, the question asked (<see cref="BackupQuestion"/>). Nothing is
    /// changed until the yes.
    /// </summary>
    public async Task OpenBackupAsync(Func<Task<string>> read)
    {
        pendingBackup = null;
        Say(null);
        try
        {
            string text = await read();
            string? dir = DataFolder;
            // (As the next start will read it: network paths only to computers the library knows.)
            var backup = await Task.Run(() => SettingsBackup.Read(text, dir is null ? null : SettingsBackup.KnownHosts(dir)));
            // (And by the core's own readers: a playlist it wouldn't read would leave none.)
            if (backup is null || backup.IsEmpty || !await BackupReadsAsync(backup))
            {
                Say("settings.backupNotOne");
                return;
            }
            pendingBackup = (text, backup.App);
            RefreshBackup(player.Strings);
        }
        catch (Exception e)
        {
            Say("settings.backupFailed", e.Message);
        }
    }

    /// <summary>The yes: the backup waits in the data folder for the next start, which comes at once (<see cref="RestartAsked"/>).</summary>
    public async Task ConfirmRestoreAsync()
    {
        if (pendingBackup is not (var text, _))
        {
            return;
        }
        try
        {
            string dir = DataFolder ?? throw new IOException("no settings folder");
            await Task.Run(() => SettingsBackup.Stage(dir, text));
            pendingBackup = null;
            RefreshBackup(player.Strings);
            RestartAsked?.Invoke();
        }
        catch (Exception e)
        {
            pendingBackup = null;
            Say("settings.backupFailed", e.Message);
        }
    }

    public void CancelRestore()
    {
        pendingBackup = null;
        RefreshBackup(player.Strings);
    }

    /// <summary>The restore left by the last run couldn't be put in place (the settings are as they were): the page says why.</summary>
    public void RestoreFailed(string detail) => Say("settings.backupFailed", detail);

    /// <summary>The app couldn't start again by itself: the restore waits for the next start, and the page says so.</summary>
    public void RestoreWaits() => Say("settings.backupStaged");

    /// <summary>
    /// Every file of <paramref name="backup"/> reads as the core reads its own
    /// (<see cref="SettingsBackup.Read"/> checks their shape only): one that wouldn't would be set
    /// aside at the next start, its settings gone.
    /// </summary>
    private async Task<bool> BackupReadsAsync(SettingsBackup.Backup backup)
    {
        foreach (var (name, json) in backup.Files)
        {
            // (The UI's own settings are no store of the core's.)
            if (json is null || !SettingsBackup.CoreStores.Contains(name))
            {
                continue;
            }
            try
            {
                if (!await api.StoreReadsAsync(name, json.ToJsonString()))
                {
                    return false;
                }
            }
            catch (Exception)
            {
                return false;
            }
        }
        return true;
    }
}
