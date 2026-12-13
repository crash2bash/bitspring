using System.Text;
using BitSpring.Core;

namespace BitSpring.App;

/// <summary>
/// One BitSpring per data folder. A second start of the same build (a file opened from Explorer,
/// the shortcut clicked again) hands its command line to the one already running and ends
/// (Program.cs, the Windows App SDK's AppInstance); the running one queues the files and folders
/// it names, never playing them, and comes forward, unless it runs out of sight
/// (<c>--background</c>). The development, website and Store builds keep data folders of their
/// own, so each is one of its own and they never meet. Runs on the stand-in, snapshots and the
/// tests' tasks touch no data and are never single: they never hand anything to a running app.
/// What decides all that is here (no WinUI: the tests read this file).
/// </summary>
public static class SingleInstance
{
    /// <summary>The key a start registers under (the data folder's identifier); null: this start stays on its own.</summary>
    public static string? KeyFor(StartOptions options) =>
        options.Core != CoreChoice.Real || options.Snapshot is not null || options.DebugTask is not null
            ? null
            : "BitSpring." + CoreFolders.IdentifierOf(options.Folders);

    /// <summary>
    /// What a second start asked for, from the command line it was started with (the program
    /// first, if it is there: an unpackaged app's activation has it, a packaged one's may not).
    /// Only its files and folders are acted on; a path relative to its working folder, which
    /// this process can't know, is left out.
    /// </summary>
    public static StartOptions Forwarded(string commandLine, AppBuild build)
    {
        var args = Arguments(commandLine);
        int skip = args.Count > 0 && IsProgram(args[0]) ? 1 : 0;
        return StartOptions.Parse(args.Skip(skip).ToArray(), build, forwarded: true);
    }

    /// <summary>Whether a second start brings the running app's window forward: not when it runs out of sight.</summary>
    public static bool BringsForward(StartOptions running) => !running.Background;

    /// <summary>
    /// The command line that starts this build again (a restore of the settings, put in place
    /// before the core reads anything): this start's own options, so that it runs as this one did
    /// (its folders, out of sight or not), without its files (queued already: the queue is kept)
    /// or what it opened for a look; and <c>--after=</c> this process, which the new one waits
    /// for (till this one has gone, the new one would be handed over to it and end).
    /// </summary>
    public static IReadOnlyList<string> RestartArguments(IReadOnlyList<string> started, int processId) =>
    [
        .. started.Where(a => a.StartsWith("--", StringComparison.Ordinal) && !IsOneOff(a)),
        "--after=" + processId.ToString(System.Globalization.CultureInfo.InvariantCulture),
    ];

    private static bool IsOneOff(string arg)
    {
        string name = arg.Contains('=', StringComparison.Ordinal) ? arg[..arg.IndexOf('=', StringComparison.Ordinal)] : arg;
        return name is "--after" or "--open" or "--scroll" or "--section" or "--view" or "--snapshot" or "--snapshot-xaml";
    }

    private static bool IsProgram(string arg) =>
        Path.GetFileName(arg).Equals("BitSpring.exe", StringComparison.OrdinalIgnoreCase)
        || (Environment.ProcessPath is { } self && arg.Equals(self, StringComparison.OrdinalIgnoreCase));

    /// <summary>
    /// A command line split as a C program's start-up code splits it (the Microsoft C runtime's
    /// rules, as CommandLineToArgvW): spaces and tabs part the arguments outside quotes; 2n
    /// backslashes then a quote are n backslashes and the quote opens or closes; 2n+1 backslashes
    /// then a quote are n backslashes and a quote; other backslashes are themselves; inside quotes
    /// two quotes are one.
    /// </summary>
    public static IReadOnlyList<string> Arguments(string commandLine)
    {
        var args = new List<string>();
        var current = new StringBuilder();
        bool inQuotes = false;
        bool any = false;
        int i = 0;
        while (i < commandLine.Length)
        {
            char c = commandLine[i];
            if (c == '\\')
            {
                int count = 0;
                while (i < commandLine.Length && commandLine[i] == '\\')
                {
                    count++;
                    i++;
                }
                if (i < commandLine.Length && commandLine[i] == '"')
                {
                    current.Append('\\', count / 2);
                    if (count % 2 == 1)
                    {
                        current.Append('"');
                        i++;
                    }
                    // (An even run: the quote is read next, as a quote.)
                }
                else
                {
                    current.Append('\\', count);
                }
                any = true;
                continue;
            }
            if (c == '"')
            {
                if (inQuotes && i + 1 < commandLine.Length && commandLine[i + 1] == '"')
                {
                    current.Append('"');
                    i += 2;
                }
                else
                {
                    inQuotes = !inQuotes;
                    i++;
                }
                any = true;
                continue;
            }
            if ((c == ' ' || c == '\t') && !inQuotes)
            {
                if (any)
                {
                    args.Add(current.ToString());
                    current.Clear();
                    any = false;
                }
                i++;
                continue;
            }
            current.Append(c);
            any = true;
            i++;
        }
        if (any)
        {
            args.Add(current.ToString());
        }
        return args;
    }
}
