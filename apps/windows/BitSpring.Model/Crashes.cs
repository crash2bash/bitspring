using System.Globalization;
using System.Text;
using System.Text.Json;
using CommunityToolkit.Mvvm.ComponentModel;

namespace BitSpring.Model;

// Error reports of earlier runs (crash.rs, CrashNotice.svelte; Android's Crash.kt and App.kt's
// noteCrashes): kept on this device in crash.txt, where the core writes its own and the app what
// brought it down. The app sends them nowhere: at the next start it says there is one and shows it.

public sealed partial class PlayerApi
{
    /// <summary>The reports of earlier runs, any paths taken out by the core; null: none.</summary>
    public Task<string?> CrashReportAsync() => Ask("crash_report", null, Json.String);

    /// <summary>The listener has dealt with the reports (sent them or not): forgotten.</summary>
    public Task CrashDismissAsync() => Run("crash_dismiss", null);
}

public sealed partial class FakeBackend
{
    /// <summary>A report as crash.rs writes one (<see cref="FakeScene.Crash"/>): the version, the system, the error and where.</summary>
    private const string DemoCrash = """
        BitSpring 0.30.3 — error report
        Time: 2026-12-02 21:14 UTC
        System: Windows (10.0.26100.4351), x86_64
        Thread: queue
        Error: attempt to subtract with overflow
        Where: engine/src/playback.rs:1184
        Trace:
          hifi_engine::playback::Playback::queue_next
          hifi_engine::playback::Playback::run
        """;

    /// <summary>The report waiting to be read; null: none.</summary>
    private string? crash;

    private byte[]? CrashAnswer(string command)
    {
        switch (command)
        {
            case "crash_report":
                return JsonSerializer.SerializeToUtf8Bytes(crash, Json.String);
            case "crash_dismiss":
                crash = null;
                return Null;
            default:
                return null;
        }
    }
}

/// <summary>
/// The report of an earlier run's error, as the window's notice shows it (CrashNotice.svelte):
/// what it holds and doesn't, the text itself on demand, and the ways out: copied, taken to
/// GitHub's page for a new issue (nothing is put in the address: the listener pastes the text), or
/// deleted. While it is up the other notices wait.
/// </summary>
public sealed partial class CrashStore : ObservableObject
{
    private readonly PlayerApi api;
    private readonly PlayerStore player;
    private readonly IUiDispatcher ui;

    public CrashStore(PlayerApi api, PlayerStore player, IUiDispatcher ui)
    {
        this.api = api;
        this.player = player;
        this.ui = ui;
        player.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(PlayerStore.Strings))
            {
                OnPropertyChanged(nameof(ShowLabel));
                OnPropertyChanged(nameof(CopyLabel));
            }
        };
    }

    /// <summary>The text of the reports; "" with none.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(HasReport))]
    public partial string Report { get; private set; } = "";

    /// <summary>There is a report: the notice is up.</summary>
    public bool HasReport => Report.Length > 0;

    /// <summary>The report's text is open in the notice.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(ShowLabel))]
    public partial bool Shown { get; private set; }

    /// <summary>The report is in the clipboard.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(CopyLabel))]
    public partial bool Copied { get; private set; }

    /// <summary>"Show the report", "Hide the report"</summary>
    public string ShowLabel => player.Strings.T(Shown ? "crash.hide" : "crash.show");

    /// <summary>"Copy", then "Copied to the clipboard"</summary>
    public string CopyLabel => player.Strings.T(Copied ? "eq.copied" : "crash.copy");

    /// <summary>The reports read, once at the start. (None that can be read: nothing to say.)</summary>
    public async Task LoadAsync()
    {
        string? report = null;
        try
        {
            report = await api.CrashReportAsync().ConfigureAwait(false);
        }
        catch (Exception)
        {
            // The next start asks again.
        }
        await ui.Resume();
        Report = report?.Trim() ?? "";
    }

    /// <summary>The report's text shown, or put away.</summary>
    public void ToggleShown() => Shown = !Shown;

    /// <summary>The report into the clipboard with <paramref name="put"/>; refused (another app has it open), the text shows, to be selected by hand.</summary>
    public void Copy(Action<string> put)
    {
        try
        {
            put(Report);
            Copied = true;
        }
        catch (Exception)
        {
            Shown = true;
        }
    }

    /// <summary>The reports deleted, sent or not.</summary>
    public async Task DismissAsync()
    {
        Report = "";
        Shown = Copied = false;
        try
        {
            await api.CrashDismissAsync().ConfigureAwait(false);
        }
        catch (Exception)
        {
            // Still there: the next start says so again.
        }
    }
}

/// <summary>
/// A note of what brought the app down, for the next start (App.kt's noteCrashes): an exception
/// nothing caught, appended to the file the core keeps its own reports in, as it writes them: with
/// no path or address in it.
/// </summary>
public static class CrashNotes
{
    /// <summary>The core's file, in the data folder (crash.rs).</summary>
    public const string FileName = "crash.txt";

    /// <summary>Past this the file starts over: a crash loop mustn't fill the disk (crash.rs's MAX_BYTES).</summary>
    private const long MaxBytes = 64 * 1024;

    /// <summary>The most of an exception's text that is kept.</summary>
    private const int MaxText = 6000;

    private static int noted;

    /// <summary>
    /// The exception that ends this run, written into <paramref name="dataFolder"/>: once (Windows
    /// tells of the same one in two places), and never throwing (there is nobody left to catch it).
    /// </summary>
    public static void Note(string dataFolder, string version, string system, string thread, Exception error)
    {
        if (Interlocked.Exchange(ref noted, 1) == 1)
        {
            return;
        }
        try
        {
            Append(dataFolder, Compose(version, system, thread, error.ToString(), DateTimeOffset.UtcNow));
        }
        catch (Exception)
        {
            // No report, then.
        }
    }

    /// <summary>One report, as the listener reads it (crash.rs's <c>compose</c>).</summary>
    public static string Compose(string version, string system, string thread, string error, DateTimeOffset when)
    {
        string text = Scrub(error.ReplaceLineEndings("\n").Trim());
        return $"BitSpring {version} — error report\n"
            + $"Time: {when.UtcDateTime.ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture)} UTC\n"
            + $"System: {system}\nThread: {thread}\n"
            + $"Error (Windows app):\n{(text.Length > MaxText ? text[..MaxText] : text)}";
    }

    /// <summary>
    /// Takes out whatever looks like a path or an address, from where it starts to the end of the
    /// line, or to the closing quote when it is quoted (crash.rs's <c>scrub</c>, rule for rule).
    /// </summary>
    public static string Scrub(string text) => string.Join('\n', text.Split('\n').Select(ScrubLine));

    private static string ScrubLine(string line)
    {
        var clean = new StringBuilder();
        int i = 0;
        while (i < line.Length)
        {
            if (!PathStarts(line, i))
            {
                clean.Append(line[i++]);
                continue;
            }
            clean.Append("<path>");
            char? close = i > 0 ? line[i - 1] switch { '“' => '”', '«' => '»', '"' or '\'' or '`' => line[i - 1], _ => null } : null;
            int end = close is char c ? line.IndexOf(c, i) : -1;
            if (end < 0)
            {
                break;
            }
            i = end;
        }
        return clean.ToString();
    }

    private static bool PathStarts(string line, int i)
    {
        if (i > 0 && (char.IsLetterOrDigit(line[i - 1]) || line[i - 1] is '_' or '.' or '-' or '/' or '\\' or '<'))
        {
            return false;
        }
        var rest = line.AsSpan(i);
        char At(int n) => i + n < line.Length ? line[i + n] : '\0';
        // /Users/…; ~/Music/…; C:\Users\…, D:/Music/…; \\server\share
        if ((rest[0] == '/' && (char.IsLetterOrDigit(At(1)) || At(1) is '.' or '_' or '~') && rest[1..].Contains('/'))
            || (rest[0] == '~' && At(1) == '/')
            || (char.IsAsciiLetter(rest[0]) && At(1) == ':' && (At(2) is '\\' or '/') && At(3) != '/')
            || (rest[0] == '\\' && At(1) == '\\'))
        {
            return true;
        }
        // file://…, https://…
        int n = 0;
        while (n < rest.Length && (char.IsAsciiLetterOrDigit(rest[n]) || rest[n] is '+' or '-' or '.'))
        {
            n++;
        }
        return n >= 2 && char.IsAsciiLetter(rest[0]) && rest[n..].StartsWith("://");
    }

    /// <summary><paramref name="report"/> after those in the file already, parted from them as the core parts its own.</summary>
    public static void Append(string dataFolder, string report)
    {
        Directory.CreateDirectory(dataFolder);
        string file = Path.Join(dataFolder, FileName);
        if (new FileInfo(file) is { Exists: true, Length: > MaxBytes })
        {
            File.Delete(file);
        }
        File.AppendAllText(file, report + "\n----\n", new UTF8Encoding(encoderShouldEmitUTF8Identifier: false));
    }
}
