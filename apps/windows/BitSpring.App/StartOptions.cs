using System.Globalization;
using BitSpring.Model;

namespace BitSpring.App;

/// <summary>Which core the app runs on.</summary>
public enum CoreChoice
{
    /// <summary>The stand-in (<see cref="FakeBackend"/>): the default until live playback (stage 3).</summary>
    Fake,

    /// <summary>The real core, bitspring_windows.dll, in the Tauri app's folders.</summary>
    Real,
}

/// <summary>
/// What the command line asks for. For use:
/// <c>--fake</c> (the default) or <c>--fake=processing</c>, the stand-in in its bit-perfect or
/// its processing scene; <c>--core</c>, the real core. For development only:
/// <c>--snapshot &lt;file.png&gt;</c> draws the window once and writes it there, then quits
/// (<c>--snapshot-xaml &lt;file.png&gt;</c>: XAML's own drawing of it, see <see cref="Snapshot"/>);
/// <c>--lang=&lt;code&gt;</c> sets the UI language (<c>ar</c>, <c>de</c>, ...) instead of the
/// setting's; <c>--size=&lt;width&gt;x&lt;height&gt;</c> (or <c>--size=min</c>) the window's size.
/// </summary>
public sealed record StartOptions
{
    public CoreChoice Core { get; init; } = CoreChoice.Fake;

    public FakeScene Scene { get; init; } = FakeScene.BitPerfect;

    /// <summary>Where the snapshot goes; null: none, the app runs as usual.</summary>
    public string? Snapshot { get; init; }

    /// <summary>The snapshot is XAML's drawing of the content, not the compositor's picture of the window.</summary>
    public bool SnapshotXaml { get; init; }

    /// <summary>A UI language's code, over the <c>language</c> setting.</summary>
    public string? Language { get; init; }

    /// <summary>The window's size in DIPs, over the default; (0, 0) for the minimum.</summary>
    public (double Width, double Height)? Size { get; init; }

    public static StartOptions Parse(IReadOnlyList<string> args)
    {
        var options = new StartOptions();
        for (int i = 0; i < args.Count; i++)
        {
            string arg = args[i];
            string? value = arg.Contains('=', StringComparison.Ordinal) ? arg[(arg.IndexOf('=', StringComparison.Ordinal) + 1)..] : null;
            string name = value is null ? arg : arg[..arg.IndexOf('=', StringComparison.Ordinal)];
            switch (name)
            {
                case "--fake":
                    options = options with
                    {
                        Core = CoreChoice.Fake,
                        Scene = value == "processing" ? FakeScene.Processing : FakeScene.BitPerfect,
                    };
                    break;
                case "--core":
                    options = options with { Core = CoreChoice.Real };
                    break;
                case "--snapshot" or "--snapshot-xaml":
                    string? path = value ?? (i + 1 < args.Count ? args[++i] : null);
                    options = options with
                    {
                        Snapshot = path is null ? null : Path.GetFullPath(path),
                        SnapshotXaml = name == "--snapshot-xaml",
                    };
                    break;
                case "--lang" when value is not null:
                    options = options with { Language = value };
                    break;
                case "--size" when value is not null:
                    options = options with { Size = SizeOf(value) };
                    break;
            }
        }
        return options;
    }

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
