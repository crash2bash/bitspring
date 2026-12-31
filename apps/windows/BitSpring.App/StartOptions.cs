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
/// dropped on the window; nothing starts by itself). The build (<see cref="AppBuild"/>, set when
/// it was built) decides whose folders the core keeps its data in; only the development build
/// hears <c>--folders=dev|website|store</c>, to look at another build's. For design work, in the
/// development build and with the stand-in only: <c>--channel=website|store</c> runs as that
/// build (the Store's without streaming), <c>--update=latest|available|installing</c> has the
/// stand-in say that of updates and checks at once. <c>--fake</c> or <c>--fake=processing</c>
/// (also <c>empty</c>, <c>unplugged</c>, <c>scanning</c>, <c>crash</c>), the stand-in core in that scene;
/// <c>--core</c>, the real one (the default). For development only: <c>--snapshot
/// &lt;file.png&gt;</c> draws the window once and writes it there, then quits
/// (<c>--snapshot-xaml &lt;file.png&gt;</c>: XAML's own drawing of it, see
/// <see cref="Snapshot"/>); <c>--section=library</c> (or <c>streaming</c>, <c>network</c>, <c>equalizer</c>) starts in that
/// section, <c>--view=tracks</c> (any of the library's sections) in that part of the library;
/// <c>--open=output</c> opens the output key's panel first (<c>--open=enhancers</c> the
/// Enhancers panel), <c>--open=settings</c> the settings page, <c>--open=folders</c> the music
/// folders dialog, <c>--open=album:&lt;title&gt;</c> that album's page (a snapshot then has it
/// too), <c>--open=headphones</c> the equalizer's headphone profiles (<c>headphones:&lt;search&gt;</c>
/// with that typed in the search), <c>--open=playlist:&lt;name&gt;</c> that playlist
/// (<c>smart</c> its smart rules' editor on "Jazz, newest first", <c>paste</c> the paste
/// dialog, <c>picker</c> "Add to playlist" from an album's page), <c>--open=lyrics</c> the
/// lyrics on Now Playing (<c>lyrics:plain</c>, <c>lyrics:none</c>, <c>lyrics:offline</c> their
/// other states, on the stand-in), <c>--open=quality:&lt;track&gt;</c> the quality dialog of
/// that track, <c>--open=folder:&lt;path&gt;</c> that folder in the Folders section
/// (<c>folder-menu:&lt;path&gt;</c> with its row's menu open), <c>--open=cover-menu</c> the
/// menu of the bar's cover, <c>--open=playing</c> the Tracks section at the track playing,<c>--open=abx</c> the blind test (<c>abx:result</c> answered through, on the
/// stand-in only), <c>--open=streaming</c> the streaming section (<c>streaming:signin</c> on the
/// service signed out of), <c>--open=network</c> the network section at the stand-in's album of
/// a media server (<c>network:signin</c> with the sign-in a computer asks for), and <c>--scroll=end</c> scrolls what is opened to its end; <c>--lang=&lt;code&gt;</c> sets the UI language (<c>ar</c>, <c>de</c>, ...) instead of
/// the setting's; <c>--size=&lt;width&gt;x&lt;height&gt;</c> (or <c>--size=min</c>) the
/// window's size; <c>--background</c> (implied by either snapshot) keeps the window out of sight:
/// transparent, never activated, not in the taskbar or Alt+Tab.
/// </summary>
public sealed record StartOptions
{
    public CoreChoice Core { get; init; } = CoreChoice.Real;

    public FakeScene Scene { get; init; } = FakeScene.BitPerfect;

    /// <summary>The build this runs as: the one it was built as (<c>--channel=</c> only for a look at another, on the stand-in).</summary>
    public AppBuild Channel { get; init; } = AppBuild.Development;

    /// <summary>Whose folders the real core keeps its data in: the build's own (the development build may be told another's).</summary>
    public AppBuild Folders { get; init; } = AppBuild.Development;

    /// <summary>What the stand-in says of updates (<c>--update=</c>); <see cref="FakeUpdate.None"/>: as a build that doesn't update itself.</summary>
    public FakeUpdate Update { get; init; } = FakeUpdate.None;

    /// <summary>
    /// Debug builds only, for the tests: a task run instead of the app (no window, no core).
    /// <c>--web-profile-make=&lt;folder&gt;</c> with <c>--web-values=&lt;file.json&gt;</c> writes
    /// those localStorage values into a new WebView2 profile at the folder, as the Tauri app's web
    /// UI kept them (WebView2 puts it in <c>&lt;folder&gt;\EBWebView</c>); <c>--web-import-check=&lt;folder&gt;</c>
    /// takes the settings over from the profile in <c>&lt;folder&gt;\local</c> into <c>&lt;folder&gt;\data</c>
    /// as a first start does.
    /// </summary>
    public (string Task, string Folder, string? Values)? DebugTask { get; init; }

    /// <summary>
    /// The process this start waits for before anything (<c>--after=&lt;pid&gt;</c>): the app that
    /// started it again to restore its settings (<see cref="SingleInstance.RestartArguments"/>),
    /// closing. Till it has gone, this start would be handed over to it.
    /// </summary>
    public int? After { get; init; }

    /// <summary>Files and folders to queue at the start.</summary>
    public IReadOnlyList<string> Paths { get; init; } = [];

    /// <summary>Where the snapshot goes; null: none, the app runs as usual.</summary>
    public string? Snapshot { get; init; }

    /// <summary>The snapshot is XAML's drawing of the content, not the compositor's picture of the window.</summary>
    public bool SnapshotXaml { get; init; }

    /// <summary>
    /// Out of sight (<c>--background</c>, and always with a snapshot): the window opens wholly
    /// transparent and click-through, without being activated, and out of the taskbar and
    /// Alt+Tab, so a run for a snapshot or a check never comes in front of what the person at the
    /// machine is doing.
    /// </summary>
    public bool Background { get; init; }

    /// <summary>What to open at the start: the output or Enhancers panel (<c>output</c>, <c>enhancers</c>), the settings (<c>settings</c>), the folders dialog (<c>folders</c>), the headphone profiles (<c>headphones</c>, <c>headphones:</c> and a search), an album's page (<c>album:</c> and its title); null: nothing.</summary>
    public string? Open { get; init; }

    /// <summary>What <see cref="Open"/> opens is scrolled to its end (<c>--scroll=end</c>), for a look at its foot.</summary>
    public bool ScrollToEnd { get; init; }

    /// <summary>The sections in the title bar's order (their places in it): Now Playing, the library, streaming, the network, the equalizer.</summary>
    public const int PlayerSection = 0, LibrarySection = 1, StreamingSection = 2, NetworkSection = 3, EqualizerSection = 4;

    /// <summary>The section to start in: 0 Now Playing (the default), 1 the library, 2 streaming, 3 the network, 4 the equalizer.</summary>
    public int Section { get; init; }

    /// <summary>The library's section to start in (<c>albums</c>, <c>tracks</c>, ...), over the saved one; null: the saved one.</summary>
    public LibView? View { get; init; }

    /// <summary>What the headphone profiles' search starts with when <see cref="Open"/> opens them (<c>headphones</c>, <c>headphones:hd 6</c>); null: not opened.</summary>
    public string? OpenHeadphones => Open is { } open && (open == "headphones" || open.StartsWith("headphones:", StringComparison.Ordinal))
        ? open.Length > "headphones:".Length ? open["headphones:".Length..] : ""
        : null;

    /// <summary>The album <see cref="Open"/> names (<c>album:Strings in Winter</c>), if it names one.</summary>
    public string? OpenAlbum => Open is { } open && open.StartsWith("album:", StringComparison.Ordinal) ? open["album:".Length..] : null;

    /// <summary>The playlist <see cref="Open"/> names (<c>playlist:Road trip</c>); "" for the playlists with the first open (<c>smart</c>, <c>paste</c>); null: not the playlists.</summary>
    public string? OpenPlaylist => Open switch
    {
        { } open when open.StartsWith("playlist:", StringComparison.Ordinal) => open["playlist:".Length..],
        "playlists" or "smart" or "paste" => "",
        _ => null,
    };

    /// <summary>
    /// The folder <see cref="Open"/> opens in the Folders section (<c>folder:C:\Users\Alex\Music\Classical</c>);
    /// <see cref="FolderMenu"/>'s too.
    /// </summary>
    public string? OpenFolder => Open is { } open && open.StartsWith("folder:", StringComparison.Ordinal) ? open["folder:".Length..] : FolderMenu;

    /// <summary>The folder whose row's menu opens at the start, in the folder above it (<c>folder-menu:</c> and its path).</summary>
    public string? FolderMenu => Open is { } open && open.StartsWith("folder-menu:", StringComparison.Ordinal) ? open["folder-menu:".Length..] : null;

    /// <summary>The track whose quality dialog <see cref="Open"/> opens (<c>quality:II. Adagio</c>).</summary>
    public string? OpenQuality => Open is { } open && open.StartsWith("quality:", StringComparison.Ordinal) ? open["quality:".Length..] : null;

    /// <summary>The blind test is to open (<c>abx</c>, <c>abx:result</c>).</summary>
    public bool OpenAbx => Open is "abx" or "abx:result";

    /// <summary>The section <see cref="Open"/> or <see cref="Section"/> starts in.</summary>
    public int StartSection => OpenAlbum is not null || OpenFolder is not null || Open is "folders" or "picker" or "cover-menu" or "playing" || OpenPlaylist is not null || OpenQuality is not null || OpenAbx || View is not null ? 1
        : Open is "streaming" or "streaming:signin" ? StreamingSection
        : Open is "network" or "network:signin" ? NetworkSection
        : OpenHeadphones is not null ? EqualizerSection
        : Open is { } o && (o.StartsWith("lyrics", StringComparison.Ordinal) || o == "idle") ? 0
        : Section;

    /// <summary>A UI language's code, over the <c>language</c> setting.</summary>
    public string? Language { get; init; }

    /// <summary>The window's size in DIPs, over the default; (0, 0) for the minimum.</summary>
    public (double Width, double Height)? Size { get; init; }

    /// <summary>
    /// The command line <paramref name="args"/> of the <paramref name="build"/> this is.
    /// <paramref name="forwarded"/>: a second start's, handed to the app already running
    /// (<see cref="SingleInstance"/>), whose working folder this process can't know: a path
    /// relative to it is left out, not resolved against the wrong folder.
    /// </summary>
    public static StartOptions Parse(IReadOnlyList<string> args, AppBuild build = AppBuild.Development, bool forwarded = false)
    {
        var options = new StartOptions { Channel = build, Folders = build };
        AppBuild? lookAs = null;
        string? webValues = null;
        List<string> paths = [];
        for (int i = 0; i < args.Count; i++)
        {
            string arg = args[i];
            if (!arg.StartsWith("--", StringComparison.Ordinal))
            {
                if (!forwarded || Path.IsPathFullyQualified(arg))
                {
                    paths.Add(Path.GetFullPath(arg));
                }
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
                            "scanning" => FakeScene.Scanning,
                            "crash" => FakeScene.Crash,
                            _ => FakeScene.BitPerfect,
                        },
                    };
                    break;
                case "--core":
                    options = options with { Core = CoreChoice.Real };
                    break;
                case "--after" when int.TryParse(value, System.Globalization.NumberStyles.None, System.Globalization.CultureInfo.InvariantCulture, out int pid) && pid > 0:
                    options = options with { After = pid };
                    break;
                case "--background":
                    options = options with { Background = true };
                    break;
                case "--folders" when FoldersOf(value) is { } folders && build.LetsFoldersChange():
                    options = options with { Folders = folders };
                    break;
                case "--channel" when FoldersOf(value) is { } channel && build == AppBuild.Development:
                    lookAs = channel;
                    break;
                case "--update" when value is not null:
                    options = options with
                    {
                        Update = value switch
                        {
                            "latest" => FakeUpdate.Latest,
                            "available" => FakeUpdate.Available,
                            "installing" => FakeUpdate.Installing,
                            _ => FakeUpdate.None,
                        },
                    };
                    break;
                case "--web-profile-make" or "--web-import-check" when !string.IsNullOrEmpty(value):
                    options = options with { DebugTask = (name[2..], Path.GetFullPath(value), null) };
                    break;
                case "--web-values" when !string.IsNullOrEmpty(value):
                    webValues = Path.GetFullPath(value);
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
                case "--scroll" when value == "end":
                    options = options with { ScrollToEnd = true };
                    break;
                case "--section" when value is not null:
                    options = options with
                    {
                        Section = value switch
                        {
                            "library" => LibrarySection,
                            "streaming" => StreamingSection,
                            "network" => NetworkSection,
                            "equalizer" => EqualizerSection,
                            _ => PlayerSection,
                        },
                    };
                    break;
                case "--view" when value is not null && Enum.TryParse(value, ignoreCase: true, out LibView view) && Enum.IsDefined(view):
                    options = options with { View = view };
                    break;
                case "--lang" when value is not null:
                    options = options with { Language = value };
                    break;
                case "--size" when value is not null:
                    options = options with { Size = SizeOf(value) };
                    break;
            }
        }
        if (options.DebugTask is { } task)
        {
            options = options with { DebugTask = task with { Values = webValues } };
        }
        if (options.Core == CoreChoice.Fake && lookAs is { } look)
        {
            // (A look at another build, on the stand-in only: the real core keeps to the build's own.)
            options = options with { Channel = look };
        }
        if (options.Core != CoreChoice.Fake)
        {
            options = options with { Update = FakeUpdate.None };
        }
        return options with { Paths = paths, Background = options.Background || options.Snapshot is not null };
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
