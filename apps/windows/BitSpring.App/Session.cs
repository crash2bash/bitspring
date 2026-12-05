using System.Reflection;
using BitSpring.App.Theme;
using BitSpring.Core;
using BitSpring.Model;
using Microsoft.UI.Dispatching;

namespace BitSpring.App;

/// <summary>
/// The UI thread as the stores see it: the window's <see cref="DispatcherQueue"/>.
/// </summary>
public sealed class DispatcherQueueUi(DispatcherQueue queue) : IUiDispatcher
{
    public bool HasThreadAccess => queue.HasThreadAccess;

    public void Post(Action action) => queue.TryEnqueue(() => action());
}

/// <summary>
/// What the app runs on, for as long as it runs: the core (the real one or the stand-in), the
/// player's store over it and the meters. One per process, made by the main window once it
/// exists (the real core is given its handle for the system's media controls).
/// </summary>
public sealed class Session
{
    private Session(IBackend backend, RustBackend? rust, PlayerStore store, PlayerApi api, StartOptions options)
    {
        Backend = backend;
        Rust = rust;
        Store = store;
        Meters = new LevelMeters(api);
        Options = options;
    }

    /// <summary>The session, once the window has made it. The pages and the XAML's helpers read it.</summary>
    public static Session Current { get; private set; } = null!;

    /// <summary>"0.27.6": the app's version, from its assembly (set in BitSpring.App.csproj only).</summary>
    public static string Version { get; } = VersionOf(typeof(Session).Assembly);

    public IBackend Backend { get; }

    /// <summary>The real core, when the app runs on it: shut down when the app closes.</summary>
    public RustBackend? Rust { get; }

    public PlayerStore Store { get; }

    public LevelMeters Meters { get; }

    public StartOptions Options { get; }

    /// <summary>The signal's colours, as the window paints them (set by the window once its resources are up).</summary>
    public SignalPaint Paint { get; set; } = null!;

    /// <summary>
    /// Makes the session for <paramref name="options"/>, on the UI thread of the window
    /// <paramref name="hwnd"/>. The real core is started here, and asked for nothing that plays:
    /// <see cref="PlayerStore.LoadAsync"/> reads its state and sends the saved settings, no more.
    /// </summary>
    public static Session Start(StartOptions options, nint hwnd, IUiDispatcher ui)
    {
        var dictionaries = Dictionaries.Locate();
        Session session;
        if (options.Core == CoreChoice.Real)
        {
            var folders = CoreFolders.Standard(AppBuild.Website);
            var rust = RustBackend.Start(folders, Version, hwnd);
            var settings = UiSettings.InFolder(folders.Data);
            var api = new PlayerApi(rust);
            var store = new PlayerStore(api, settings, StringsFor(options, settings, dictionaries), ui);
            session = new Session(rust, rust, store, api, options);
        }
        else
        {
            var fake = new FakeBackend(options.Scene);
            var settings = new UiSettings(fake.UiSettingsValues());
            var api = new PlayerApi(fake);
            var store = new PlayerStore(api, settings, StringsFor(options, settings, dictionaries), ui);
            store.AdoptQueue(fake.SampleQueue, fake.StartIndex);
            store.RememberDurations(fake.SampleDurations);
            session = new Session(fake, null, store, api, options);
        }
        Current = session;
        return session;
    }

    /// <summary>The language: the command line's, else the <c>language</c> setting (the system's on <c>auto</c>).</summary>
    private static Strings StringsFor(StartOptions options, UiSettings settings, Dictionaries dictionaries)
    {
        var locale = options.Language is { } code
            ? UiLocale.OfCode(code) ?? UiLocale.Match(code) ?? UiLocale.English
            : UiLocale.Resolve(settings.String("language", UiLocale.Auto), UiLocale.SystemTags());
        return new Strings(locale, dictionaries);
    }

    /// <summary>The window can be seen (not minimised, not hidden): the store polls, the meters draw.</summary>
    public bool Visible { get; private set; }

    /// <summary><see cref="Visible"/> changed.</summary>
    public event Action? VisibleChanged;

    public void SetVisible(bool on)
    {
        if (on == Visible)
        {
            return;
        }
        Visible = on;
        Store.SetVisible(on);
        VisibleChanged?.Invoke();
    }

    /// <summary>The app is closing: the real core stops playing and gives the DAC back.</summary>
    public void Shutdown() => Rust?.Shutdown();

    private static string VersionOf(Assembly assembly)
    {
        var v = assembly.GetName().Version;
        return v is null ? "0.0.0" : $"{v.Major}.{v.Minor}.{Math.Max(v.Build, 0)}";
    }
}
