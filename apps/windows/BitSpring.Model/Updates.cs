using System.Text.Json;
using System.Text.RegularExpressions;
using BitSpring.Core;

namespace BitSpring.Model;

// The website build's updates, as api.ts has them (update_check, update_install,
// update_progress): checked quietly a little after the start and daily, offered in a notice,
// installed only when asked. Settable properties, for the reason Types.cs gives.

/// <summary>A newer version (api.ts's <c>UpdateInfo</c>): its notes are the release's, in Markdown.</summary>
public sealed record UpdateInfo
{
    public string Version { get; set; } = "";
    public string? Notes { get; set; }
    public string? Date { get; set; }
}

/// <summary>What <c>update_check</c> answers.</summary>
public sealed record UpdateCheck
{
    /// <summary>This build updates itself: the website's, in a release build (the Store's and a development build: false, and nothing shows).</summary>
    public bool Enabled { get; set; }
    public string Current { get; set; } = "";
    public UpdateInfo? Update { get; set; }
}

/// <summary>The stand-in core's update, for design work (<c>--update=</c>): none (a build that doesn't update itself), the newest already, one to offer, or one installing.</summary>
public enum FakeUpdate
{
    None,
    Latest,
    Available,
    Installing,
}

public sealed partial class PlayerApi
{
    // MARK: Updates

    /// <summary>Asks the update feeds (only in a build that updates itself; otherwise says <c>enabled: false</c> at once).</summary>
    public Task<UpdateCheck> UpdateCheckAsync() => Need("update_check", null, Json.UpdateCheck);

    /// <summary>
    /// Downloads and checks the newer version's installer. Done means the app is to quit now (it
    /// saves as on any close); the installer then starts, replaces it and starts it again.
    /// </summary>
    public Task UpdateInstallAsync() => Run("update_install", null);

    /// <summary>[downloaded, total] bytes of the install going on (total 0: not known yet).</summary>
    public async Task<(long Done, long Total)> UpdateProgressAsync()
    {
        var pair = await Need("update_progress", null, Json.ListInt64).ConfigureAwait(false);
        return (pair.ElementAtOrDefault(0), pair.ElementAtOrDefault(1));
    }
}

public sealed partial class FakeBackend
{
    /// <summary>What the stand-in says of updates (<see cref="FakeUpdate.None"/>: this build doesn't update itself).</summary>
    public FakeUpdate Update { get; set; } = FakeUpdate.None;

    /// <summary>The app's version, as the stand-in says it.</summary>
    public string AppVersion { get; set; } = "0.28.0";

    /// <summary>The version the stand-in offers.</summary>
    public const string OfferedVersion = "0.28.1";

    private const string OfferedNotes = """
        ## What's new
        - **Gapless** playback across CUE sheets
        - Faster library scans on network folders
        - Fixes: the `Enhancers` key on high-contrast themes
        """;

    private long updateDone;

    private byte[]? UpdateAnswer(string command)
    {
        switch (command)
        {
            case "update_check":
                var check = new UpdateCheck
                {
                    Enabled = Update != FakeUpdate.None,
                    Current = AppVersion,
                    Update = Update is FakeUpdate.Available or FakeUpdate.Installing
                        ? new UpdateInfo { Version = OfferedVersion, Notes = OfferedNotes, Date = "2026-12-04T12:00:00Z" }
                        : null,
                };
                return JsonSerializer.SerializeToUtf8Bytes(check, Json.UpdateCheck);
            case "update_progress":
                // (Installing: 42 % of an 88 MB installer, standing still for a look at it.)
                long total = Update == FakeUpdate.Installing ? 88_000_000 : 0;
                return JsonSerializer.SerializeToUtf8Bytes(new List<long> { Update == FakeUpdate.Installing ? 36_960_000 : updateDone, total }, Json.ListInt64);
            case "update_install":
                if (Update != FakeUpdate.Available)
                {
                    throw CoreException.Other("there is no newer version");
                }
                updateDone = 88_000_000;
                return Null;
            default:
                return null;
        }
    }

    /// <summary>An install that never ends (<see cref="FakeUpdate.Installing"/>): its progress stays on screen.</summary>
    private Task<byte[]>? HangingInstall(string command) =>
        command == "update_install" && Update == FakeUpdate.Installing ? new TaskCompletionSource<byte[]>().Task : null;
}

/// <summary>
/// The website build's updates (updates.svelte.ts): a quiet check 8 s after the start and then
/// daily, the notice when there is a newer version (put off with Later until the next start),
/// and the install with its progress. A build that doesn't update itself answers
/// <c>enabled: false</c> and nothing of this shows. The Settings page's About card checks by hand.
/// </summary>
public sealed partial class UpdateStore : CommunityToolkit.Mvvm.ComponentModel.ObservableObject
{
    public static readonly TimeSpan FirstCheck = TimeSpan.FromSeconds(8);
    public static readonly TimeSpan Daily = TimeSpan.FromDays(1);
    public static readonly TimeSpan ProgressEvery = TimeSpan.FromMilliseconds(250);

    private readonly PlayerApi api;
    private readonly PlayerStore player;
    private readonly IUiDispatcher ui;
    private readonly TimeProvider time;

    public UpdateStore(PlayerApi api, PlayerStore player, IUiDispatcher ui, TimeProvider? time = null)
    {
        this.api = api;
        this.player = player;
        this.ui = ui;
        this.time = time ?? TimeProvider.System;
        player.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName is nameof(PlayerStore.Strings) or nameof(PlayerStore.Playing))
            {
                Words();
            }
        };
    }

    private Strings S => player.Strings;

    /// <summary>This build updates itself (the core said so).</summary>
    [CommunityToolkit.Mvvm.ComponentModel.ObservableProperty]
    public partial bool Enabled { get; private set; }

    /// <summary>The version running, as the core says it ("" until it has).</summary>
    [CommunityToolkit.Mvvm.ComponentModel.ObservableProperty]
    public partial string Current { get; private set; } = "";

    /// <summary>The newer version found, if any.</summary>
    [CommunityToolkit.Mvvm.ComponentModel.ObservableProperty]
    public partial UpdateInfo? Update { get; private set; }

    [CommunityToolkit.Mvvm.ComponentModel.ObservableProperty]
    public partial bool Checking { get; private set; }

    /// <summary>A check by hand found nothing newer.</summary>
    [CommunityToolkit.Mvvm.ComponentModel.ObservableProperty]
    public partial bool UpToDate { get; private set; }

    [CommunityToolkit.Mvvm.ComponentModel.ObservableProperty]
    public partial bool Installing { get; private set; }

    /// <summary>0…1 of the download, or null while its size isn't known.</summary>
    [CommunityToolkit.Mvvm.ComponentModel.ObservableProperty]
    public partial double? Progress { get; private set; }

    /// <summary>Why the last check by hand or the install failed, in words.</summary>
    [CommunityToolkit.Mvvm.ComponentModel.ObservableProperty]
    public partial string? Error { get; private set; }

    /// <summary>The version put off with Later, until the app starts again.</summary>
    [CommunityToolkit.Mvvm.ComponentModel.ObservableProperty]
    public partial string? Dismissed { get; private set; }

    // (What the XAML binds to, as plain values: a compiled binding never passes a value gone back
    // to null on to its function.)

    /// <summary>The notice is up: an update found and not put off.</summary>
    public bool NoticeShown => Update is { } u && Dismissed != u.Version;

    /// <summary>"Version 0.28.1 is available" ("" with none).</summary>
    public string AvailableLine => Update is { } u ? S.T("upd.available", ("version", u.Version)) : "";

    /// <summary>"You have 0.28.0."</summary>
    public string CurrentLine => S.T("upd.current", ("version", Current));

    /// <summary>The release notes as plain lines (<see cref="PlainNotes"/>).</summary>
    public IReadOnlyList<string> Notes => PlainNotes(Update?.Notes);

    public bool HasNotes => Notes.Count > 0;

    /// <summary>The notes as one block of lines, for a text block.</summary>
    public string NotesText => string.Join("\n", Notes);

    public string WhatsNewLabel => S.T("upd.whatsNew");

    public string InstallLabel => S.T("upd.install");

    public string LaterLabel => S.T("upd.later");

    public string TitleLabel => S.T("upd.title");

    /// <summary>"Downloading the update: 42%" (or without the share while the size isn't known).</summary>
    public string ProgressLine => Progress is double p
        ? S.T("upd.downloadingPct", ("percent", S.Num((int)Math.Round(p * 100))))
        : S.T("upd.downloading");

    /// <summary>0…100 for the bar.</summary>
    public double ProgressPercent => (Progress ?? 0) * 100;

    /// <summary>The bar has no size to go by yet: it runs without one.</summary>
    public bool ProgressUnknown => Progress is null;

    /// <summary>"The app restarts to finish, which stops playback." while something plays (else "").</summary>
    public string RestartNote => player.Playing ? S.T("upd.restartNote") : "";

    public bool HasRestartNote => RestartNote.Length > 0;

    /// <summary>The Install and Later keys show (not while installing).</summary>
    public bool Offering => !Installing;

    public string ErrorText => Error ?? "";

    public bool HasError => Error is not null;

    // MARK: Settings → About

    /// <summary>"Check for updates", "Checking…".</summary>
    public string CheckLabel => S.T(Checking ? "upd.checking" : "upd.check");

    /// <summary>The About card's Check key: the build updates itself and no update is waiting.</summary>
    public bool CheckOffered => Enabled && Update is null;

    public bool CheckIdle => !Checking && !Installing;

    /// <summary>"Show the update": one is waiting and was put off.</summary>
    public bool ShowAgainOffered => Enabled && Update is { } u && Dismissed == u.Version;

    public string ShowAgainLabel => S.T("upd.show");

    /// <summary>The About card's line: the update found, "You have the latest version.", or why a check failed ("" when none of these).</summary>
    public string AboutStatus => !Enabled ? ""
        : Update is not null ? AvailableLine
        : UpToDate ? S.T("upd.upToDate")
        : Error ?? "";

    public bool HasAboutStatus => AboutStatus.Length > 0;

    /// <summary>The About status is an error.</summary>
    public bool AboutStatusIsError => Enabled && Update is null && !UpToDate && Error is not null;

    // MARK: Checking

    /// <summary>
    /// The quiet checks: the first <see cref="FirstCheck"/> after the start, then every day.
    /// Dispose to stop them (the app closing).
    /// </summary>
    public IDisposable StartChecks()
    {
        var first = time.CreateTimer(_ => ui.Post(() => _ = CheckAsync()), null, FirstCheck, Timeout.InfiniteTimeSpan);
        var daily = time.CreateTimer(_ => ui.Post(() => _ = CheckAsync()), null, FirstCheck + Daily, Daily);
        return new Both(first, daily);
    }

    /// <summary>
    /// Asks for a newer version. A quiet check that fails (offline) says nothing; one by hand
    /// (<paramref name="manual"/>) says why, says when there is nothing newer, and brings back an
    /// update put off.
    /// </summary>
    public async Task CheckAsync(bool manual = false)
    {
        if (Checking || Installing)
        {
            return;
        }
        Checking = true;
        UpToDate = false;
        if (manual)
        {
            Error = null;
        }
        Words();
        try
        {
            var r = await api.UpdateCheckAsync();
            await ui.Resume();
            Enabled = r.Enabled;
            Current = r.Current;
            Update = r.Update;
            UpToDate = manual && r.Update is null;
            if (manual && r.Update is not null)
            {
                Dismissed = null;
            }
        }
        catch (Exception e)
        {
            await ui.Resume();
            if (manual)
            {
                Error = S.ErrorText(PlayerApi.EngineErrorOf(e));
            }
        }
        finally
        {
            Checking = false;
            Words();
        }
    }

    /// <summary>
    /// The installer is downloaded and checked: the app is to save and quit now (the window
    /// closes; the core's shutdown starts the installer, which waits for the app to be gone).
    /// </summary>
    public event Action? ReadyToQuit;

    /// <summary>Downloads the update with its progress; when it is ready, <see cref="ReadyToQuit"/>. A failure is said in the notice.</summary>
    public async Task InstallAsync()
    {
        if (Installing || Update is null)
        {
            return;
        }
        Installing = true;
        Error = null;
        Progress = null;
        Words();
        using var poll = time.CreateTimer(_ => _ = PollProgressAsync(), null, ProgressEvery, ProgressEvery);
        progressPoll = poll;
        bool ready = false;
        try
        {
            await api.UpdateInstallAsync();
            ready = true;
        }
        catch (Exception e)
        {
            await ui.Resume();
            if (stopped)
            {
                return;
            }
            Error = S.ErrorText(PlayerApi.EngineErrorOf(e));
        }
        await ui.Resume();
        progressPoll = null;
        if (stopped)
        {
            // (The app closed meanwhile: there is no window to say anything in.)
            return;
        }
        Installing = false;
        Words();
        if (ready)
        {
            ReadyToQuit?.Invoke();
        }
    }

    private int polling;
    private ITimer? progressPoll;
    private bool stopped;

    /// <summary>
    /// The app is closing (on the UI thread): no more progress asked for or shown, and a download
    /// still under way ends with the core, unsaid.
    /// </summary>
    public void Stop()
    {
        stopped = true;
        progressPoll?.Dispose();
        progressPoll = null;
    }

    private async Task PollProgressAsync()
    {
        if (stopped)
        {
            return;
        }
        // (One at a time: a slow answer isn't asked for again meanwhile.)
        if (Interlocked.Exchange(ref polling, 1) == 1)
        {
            return;
        }
        try
        {
            var (done, total) = await api.UpdateProgressAsync();
            ui.Post(() =>
            {
                if (Installing && !stopped)
                {
                    Progress = total > 0 ? Math.Min(1, (double)done / total) : null;
                    Words();
                }
            });
        }
        catch (Exception)
        {
            // (The next tick asks again.)
        }
        finally
        {
            Volatile.Write(ref polling, 0);
        }
    }

    /// <summary>Later: the notice goes until the app starts again (Settings → About can bring it back).</summary>
    public void Later()
    {
        Dismissed = Update?.Version;
        Words();
    }

    /// <summary>"Show the update" in Settings → About.</summary>
    public void ShowAgain()
    {
        Dismissed = null;
        Words();
    }

    /// <summary>Release notes as plain lines, at most 12 (they are written in Markdown on GitHub): updates.svelte.ts's plainNotes.</summary>
    public static IReadOnlyList<string> PlainNotes(string? notes)
    {
        if (string.IsNullOrEmpty(notes))
        {
            return [];
        }
        return
        [
            .. notes.Split('\n')
                .Select(l => Bullet().Replace(l.Replace("**", "", StringComparison.Ordinal), "• ").Replace("`", "", StringComparison.Ordinal).Trim())
                .Where(l => l.Length > 0)
                .Take(12),
        ];
    }

    [GeneratedRegex(@"^\s*[-*]\s+")]
    private static partial Regex Bullet();

    /// <summary>Every derived value changed (they are cheap; the words follow the language).</summary>
    private void Words()
    {
        foreach (string name in Derived)
        {
            OnPropertyChanged(name);
        }
    }

    private static readonly string[] Derived =
    [
        nameof(NoticeShown), nameof(AvailableLine), nameof(CurrentLine), nameof(Notes), nameof(HasNotes), nameof(NotesText),
        nameof(WhatsNewLabel), nameof(InstallLabel), nameof(LaterLabel), nameof(TitleLabel), nameof(ProgressLine),
        nameof(ProgressPercent), nameof(ProgressUnknown), nameof(RestartNote), nameof(HasRestartNote), nameof(Offering),
        nameof(ErrorText), nameof(HasError), nameof(CheckLabel), nameof(CheckOffered), nameof(CheckIdle),
        nameof(ShowAgainOffered), nameof(ShowAgainLabel), nameof(AboutStatus), nameof(HasAboutStatus), nameof(AboutStatusIsError),
    ];

    private sealed class Both(ITimer first, ITimer daily) : IDisposable
    {
        public void Dispose()
        {
            first.Dispose();
            daily.Dispose();
        }
    }
}
