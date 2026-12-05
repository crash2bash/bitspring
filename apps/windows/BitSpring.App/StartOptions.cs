using System.Globalization;
using BitSpring.Core;
using BitSpring.Model;

namespace BitSpring.App;

/// <summary>Which core the app runs on.</summary>
public enum CoreChoice
{
    /// <summary>The real core, bitspring_windows.dll: the default.</summary>
    Real,

    /// <summary>The stand-in (<see cref="FakeBackend"/>), for design work: nothing is opened, nothing plays.</summary>
    Fake,
}

/// <summary>
/// What the command line asks for. For use: the paths of files and folders to queue (as if
/// dropped on the window; nothing starts by itself); <c>--folders=dev|website|store</c>, whose
/// folders the core keeps its data in (<see cref="AppBuild"/>; <c>dev</c>, the native app's own,
/// is the default until stage 8). For design work: <c>--fake</c> or <c>--fake=processing</c>
/// (also <c>empty</c>, <c>unplugged</c>), the stand-in core in that scene; <c>--core</c>, the
/// real one (the default). For development only: <c>--snapshot &lt;file.png&gt;</c> draws the
/// window once and writes it there, then quits (<c>--snapshot-xaml &lt;file.png&gt;</c>: XAML's
/// own drawing of it, see <see cref="Snapshot"/>); <c>--open=output</c> opens the output key's
/// panel first (a snapshot then has it too); <c>--lang=&lt;code&gt;</c> sets the UI language
/// (<c>ar</c>, <c>de</c>, ...) instead of the setting's; <c>--size=&lt;width&gt;x&lt;height&gt;</c>
/// (or <c>--size=min</c>) the window's size.
/// </summary>
public sealed record StartOptions
{
    public CoreChoice Core { get; init; } = CoreChoice.Real;

    public FakeScene Scene { get; init; } = FakeScene.BitPerfect;

    /// <summary>Whose folders the real core keeps its data in.</summary>
    public AppBuild Folders { get; init; } = AppBuild.Development;

    /// <summary>Files and folders to queue at the start.</summary>
    public IReadOnlyList<string> Paths { get; init; } = [];

    /// <summary>Where the snapshot goes; null: none, the app runs as usual.</summary>
    public string? Snapshot { get; init; }

    /// <summary>The snapshot is XAML's drawing of the content, not the compositor's picture of the window.</summary>
    public bool SnapshotXaml { get; init; }

    /// <summary>A title-bar panel to open at the start (<c>output</c>); null: none.</summary>
    public string? Open { get; init; }

    /// <summary>A UI language's code, over the <c>language</c> setting.</summary>
    public string? Language { get; init; }

    /// <summary>The window's size in DIPs, over the default; (0, 0) for the minimum.</summary>
    public (double Width, double Height)? Size { get; init; }

    public static StartOptions Parse(IReadOnlyList<string> args)
    {
        var options = new StartOptions();
        List<string> paths = [];
        for (int i = 0; i < args.Count; i++)
        {
            string arg = args[i];
            if (!arg.StartsWith("--", StringComparison.Ordinal))
            {
                paths.Add(Path.GetFullPath(arg));
                continue;
            }
            string? value = arg.Contains('=', StringComparison.Ordinal) ? arg[(arg.IndexOf('=', StringComparison.Ordinal) + 1)..] : null;
            string name = value is null ? arg : arg[..arg.IndexOf('=', StringComparison.Ordinal)];
            switch (name)
            {
                case "--fake":
                    options = options with
                    {
                        Core = CoreChoice.Fake,
                        Scene = value switch
                        {
                            "processing" => FakeScene.Processing,
                            "empty" => FakeScene.Empty,
                            "unplugged" => FakeScene.Unplugged,
                            _ => FakeScene.BitPerfect,
                        },
                    };
                    break;
                case "--core":
                    options = options with { Core = CoreChoice.Real };
                    break;
                case "--folders" when FoldersOf(value) is { } folders:
                    options = options with { Folders = folders };
                    break;
                case "--snapshot" or "--snapshot-xaml":
                    string? path = value ?? (i + 1 < args.Count ? args[++i] : null);
                    options = options with
                    {
                        Snapshot = path is null ? null : Path.GetFullPath(path),
                        SnapshotXaml = name == "--snapshot-xaml",
                    };
                    break;
                case "--open" when value is not null:
                    options = options with { Open = value };
                    break;
                case "--lang" when value is not null:
                    options = options with { Language = value };
                    break;
                case "--size" when value is not null:
                    options = options with { Size = SizeOf(value) };
                    break;
            }
        }
        return options with { Paths = paths };
    }

    private static AppBuild? FoldersOf(string? value) => value switch
    {
        "dev" => AppBuild.Development,
        "website" => AppBuild.Website,
        "store" => AppBuild.Store,
        _ => null,
    };

    private static (double, double)? SizeOf(string value)
    {
        if (value == "min")
        {
            return (0, 0);
        }
        string[] parts = value.Split('x');
        return parts.Length == 2
            && double.TryParse(parts[0], NumberStyles.Float, CultureInfo.InvariantCulture, out double w)
            && double.TryParse(parts[1], NumberStyles.Float, CultureInfo.InvariantCulture, out double h)
            ? (w, h) : null;
    }
}
