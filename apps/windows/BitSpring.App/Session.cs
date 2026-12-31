using System.Reflection;
using BitSpring.App.Theme;
using BitSpring.Core;
using BitSpring.Model;
using Microsoft.UI;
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
/// player's and the library's stores over it, and the meters. One per process, made by the main
/// window once it exists (the real core is given its handle for the system's media controls).
/// </summary>
public sealed class Session
{
    /// <summary>How long closing waits for the place and the settings to reach the disk.</summary>
    private static readonly TimeSpan SaveWait = TimeSpan.FromSeconds(2);

    private readonly UiSettings settings;

    private Session(IBackend backend, RustBackend? rust, PlayerStore store, PlayerApi api, UiSettings settings, Dictionaries dictionaries, StartOptions options, nint hwnd, IUiDispatcher ui, string? dataFolder)
    {
        Backend = backend;
        Rust = rust;
        Store = store;
        Library = new LibraryStore(api, store, settings, ui);
        Enhancers = new EnhancersPanel(store, ui);
        Output = new OutputPanel(store, ui);
        Eq = new EqStore(api, store, ui);
        Streaming = new StreamingStore(api, store, settings, ui) { Allowed = options.Channel.HasStreaming() };
        Network = new NetworkStore(api, store, settings, ui);
        Updates = new UpdateStore(api, store, ui);
        Crashes = new CrashStore(api, store, ui);
        var playlists = new PlaylistStore(api, store, Library, Streaming, ui);
        Playlists = playlists;
        // (After the playlists: a backup waits for their writes on the way.)
        Settings = new SettingsStore(store, api, settings, dictionaries, UiLocale.SystemTags(), Version) { DataFolder = dataFolder, BeforeBackup = playlists.FlushAsync };
        Lyrics = new LyricsStore(api, store, Settings, settings);
        Abx = new AbxStore(api, store, ui);
        Meters = new LevelMeters(api);
        this.settings = settings;
        Options = options;
        Window = Win32Interop.GetWindowIdFromWindow(hwnd);
        headphones = options.OpenHeadphones;
    }

    /// <summary>The session, once the window has made it. The pages and the XAML's helpers read it.</summary>
    public static Session Current { get; private set; } = null!;

    /// <summary>"0.28.0": the app's version, from its assembly (BitSpringVersion in Directory.Build.props).</summary>
    public static string Version { get; } = VersionOf(typeof(Session).Assembly);

    public IBackend Backend { get; }

    /// <summary>The real core, when the app runs on it: shut down when the app closes.</summary>
    public RustBackend? Rust { get; }

    /// <summary>The app is closing (<see cref="Shutdown"/> began): nothing more is asked of the core, nothing plays again.</summary>
    public bool ShuttingDown { get; private set; }

    public PlayerStore Store { get; }

    /// <summary>The library: its folders, its lists, the album open.</summary>
    public LibraryStore Library { get; }

    public LevelMeters Meters { get; }

    /// <summary>The Enhancers panel's model.</summary>
    public EnhancersPanel Enhancers { get; }

    /// <summary>The output panel's volume, DoP and channel check.</summary>
    public OutputPanel Output { get; }

    /// <summary>The equalizer's editor: the draft, its undo, the presets' commands.</summary>
    public EqStore Eq { get; }

    /// <summary>The settings page's model.</summary>
    public SettingsStore Settings { get; }

    /// <summary>Qobuz and TIDAL: the accounts, what is looked at, the album open.</summary>
    public StreamingStore Streaming { get; }

    /// <summary>The media servers and shared folders on the network (every build has them): the servers, the folder open.</summary>
    public NetworkStore Network { get; }

    /// <summary>The playlists: the list, the one open, the picker that adds to them from anywhere.</summary>
    public PlaylistStore Playlists { get; }

    /// <summary>The lyrics on the Now Playing screen.</summary>
    public LyricsStore Lyrics { get; }

    /// <summary>The blind test while one is open.</summary>
    public AbxStore Abx { get; }

    /// <summary>The website build's updates (a build that doesn't update itself shows none of them).</summary>
    public UpdateStore Updates { get; }

    /// <summary>The report of an earlier run's error, if there is one.</summary>
    public CrashStore Crashes { get; }

    /// <summary>The quiet update checks, stopped when the app closes.</summary>
    private IDisposable? updateChecks;

    /// <summary>A blind test was asked for (the Enhancers, the quality dialog): the window opens its dialog.</summary>
    public event Action<AbxRequest>? AbxAsked;

    /// <summary>Opens a blind test of <paramref name="request"/> (one at a time).</summary>
    public void AskAbx(AbxRequest request) => AbxAsked?.Invoke(request);

    /// <summary>The streaming section was asked for (an album of a service, the playlists' "Find missing").</summary>
    public event Action? ShowStreaming;

    public void OpenStreaming() => ShowStreaming?.Invoke();

    /// <summary>The network section was asked for (the cover of a track found there).</summary>
    public event Action? ShowNetwork;

    public StartOptions Options { get; }

    /// <summary>The main window, for what the system shows over it (the file pickers).</summary>
    public WindowId Window { get; }

    /// <summary>The signal's colours, as the window paints them (set by the window once its resources are up).</summary>
    public SignalPaint Paint { get; set; } = null!;

    /// <summary>
    /// Makes the session for <paramref name="options"/>, on the UI thread of the window
    /// <paramref name="hwnd"/>. The real core is started here, in the folders the options name,
    /// and asked for nothing that plays: <see cref="StartAsync"/> reads its state, sends the saved
    /// settings and shows the place listening stopped at, waiting.
    /// </summary>
    public static Session Start(StartOptions options, nint hwnd, IUiDispatcher ui)
    {
        var dictionaries = Dictionaries.Locate();
        Session session;
        if (options.Core == CoreChoice.Real)
        {
            var folders = CoreFolders.Standard(options.Folders);
            // A restore of the settings left by the last run (Settings → Backup): put in place
            // before the core and the UI settings read anything. (Never by a snapshot's look.)
            string? restoreFailed = null;
            if (options.Snapshot is null)
            {
                try
                {
                    _ = SettingsBackup.ApplyStaged(folders.Data);
                }
                catch (Exception e) when (e is IOException or UnauthorizedAccessException)
                {
                    restoreFailed = e.Message;
                }
            }
            var rust = RustBackend.Start(folders, Version, options.Channel, hwnd);
            // (A snapshot's start options, --open=folder: and the like, mustn't stay as the user's settings.)
            var settings = options.Snapshot is null ? UiSettings.InFolder(folders.Data) : UiSettings.ReadFromFolder(folders.Data);
            var api = new PlayerApi(rust);
            var store = new PlayerStore(api, settings, StringsFor(options, settings, dictionaries), ui, new ResumeStore(folders.Data));
            session = new Session(rust, rust, store, api, settings, dictionaries, options, hwnd, ui, options.Snapshot is null ? folders.Data : null);
            if (restoreFailed is not null)
            {
                session.Settings.RestoreFailed(restoreFailed);
            }
        }
        else
        {
            var fake = new FakeBackend(options.Scene) { StreamingAvailable = options.Channel.HasStreaming(), Update = options.Update, AppVersion = Version };
            var values = fake.UiSettingsValues();
            if (options.Open == "settings")
            {
                // The settings as the design mock shows them: crossfade on, at 4 s.
                values["crossfade"] = 4.0;
            }
            if (options.Open == "enhancers" && values["dspByDevice"] is System.Text.Json.Nodes.JsonObject byDevice)
            {
                // The headphones with processing of their own, as the mock has them: something to copy from.
                var headphones = new DspEntry { Name = "WH-1000XM5", Settings = DspSettings.Defaults };
                byDevice[FakeBackend.Headphones] = System.Text.Json.JsonSerializer.SerializeToNode(headphones, ModelJson.Default.DspEntry);
            }
            if (options.Scene != FakeScene.Empty && (options.StartSection == StartOptions.EqualizerSection || options.OpenAbx))
            {
                // The equalizer as its mock shows it: "Living room" plays on the Q7 (the blind
                // test's mock has it on too: what is tested).
                fake.PlayEqOnQ7();
            }
            var settings = new UiSettings(values);
            var api = new PlayerApi(fake);
            var store = new PlayerStore(api, settings, StringsFor(options, settings, dictionaries), ui);
            if (options.Scene != FakeScene.Empty)
            {
                store.AdoptQueue(fake.SampleQueue, fake.StartIndex);
            }
            store.RememberDurations(fake.SampleDurations);
            session = new Session(fake, null, store, api, settings, dictionaries, options, hwnd, ui, dataFolder: null);
        }
        Current = session;
        return session;
    }

    /// <summary>
    /// The player's start: its state and settings (and the place kept, waiting), then the files
    /// and folders the app was started with, queued without a sound.
    /// </summary>
    public async Task StartAsync()
    {
        await Store.LoadAsync();
        await Crashes.LoadAsync();
        if (Rust is null && Options.Open == "settings")
        {
            // The stand-in's phone remote on, as the design mock shows it (the real core's
            // listens on the network: never switched on but by the listener).
            await Settings.SetRemoteAsync(true);
        }
        if (Options.Paths.Count > 0)
        {
            await Store.AddPathsAsync(Options.Paths, play: false);
        }
        // (The library's first look, its albums indexed off the UI thread: the Now Playing
        // screen's "open the album" needs it too.)
        await Library.LoadAsync();
        // (The services' state only: nothing is asked of Qobuz or TIDAL until the section is opened.)
        await Streaming.LoadAsync();
        await Playlists.LoadAsync();
        await DesignStartAsync();
        // A little after the start, then daily (the core answers at once, and says nothing, in a
        // build that doesn't update itself; the stand-in with --update= is asked at once).
        if (!ShuttingDown)
        {
            updateChecks = Updates.StartChecks();
        }
    }

    /// <summary>
    /// The stand-in's states for a look at stage 7's screens (<c>--open=lyrics:none</c>,
    /// <c>abx</c>, …): the track the mock shows, the switch it has; <c>idle</c> the queue
    /// cleared, as the listener's Clear queue leaves it. Never on the real core.
    /// </summary>
    private async Task DesignStartAsync()
    {
        if (Rust is not null)
        {
            return;
        }
        if (Options.Update != FakeUpdate.None)
        {
            // (As a check by hand: Settings → About then says what it found.)
            await Updates.CheckAsync(manual: true);
            if (Options.Update == FakeUpdate.Installing)
            {
                _ = Updates.InstallAsync();
            }
            else if (Options.Open == "settings" && Updates.NoticeShown)
            {
                // (Settings → About with the update put off: its "Show the update" key.)
                Updates.Later();
            }
        }
        if (Options.Open is not { } open)
        {
            return;
        }
        if (open == "idle")
        {
            Store.ClearQueue();
        }
        else if (open.StartsWith("lyrics", StringComparison.Ordinal))
        {
            Lyrics.SetOn(true);
            if (open == "lyrics:none")
            {
                await Store.PlayIndexAsync(3);
            }
            else if (open == "lyrics:offline")
            {
                Settings.SetLyricsOnline(true);
                await Store.PlayIndexAsync(2);
            }
            else if (open == "lyrics:plain")
            {
                await Store.PlayIndexAsync(1);
            }
        }
    }

    /// <summary>The album or artist of what plays, in the Library section (the Now Playing screen's menu, the bar at the foot).</summary>
    public event Action<LibraryGoto>? GotoLibrary;

    /// <summary>Shows <paramref name="where"/> in the library: the window goes to the section, the library to the album or artist.</summary>
    public void Goto(LibraryGoto where) => GotoLibrary?.Invoke(where);

    /// <summary>The Library section, as the library has been set (the cover's way back to the track list or a playlist).</summary>
    public event Action? ShowLibrary;

    /// <summary>The album, the artist or the folder of the track on show, in the library (the covers' menus; the folder: Android's).</summary>
    public void GotoNow(bool artist = false, bool folder = false)
    {
        if (Store.Shown is not { } shown || Store.Testing)
        {
            return;
        }
        Goto(artist ? new LibraryGoto(true, shown.Path, shown.Artist, null) : new LibraryGoto(false, shown.Path, null, shown.Album) { Folder = folder });
    }

    /// <summary>
    /// The playing track's cover clicked (the bar at the foot's, Now Playing's): back to where the
    /// queue was started, while the track still belongs to it (<see cref="CoverPlace.Of"/>): its
    /// folder, the track list, its playlist, the network section; else its album.
    /// </summary>
    public void GoToSource()
    {
        if (Store.Shown is not { } shown || Store.Testing)
        {
            return;
        }
        switch (CoverPlace.Of(Store.PlayedFrom, shown.Path))
        {
            case CoverPlace.Folder:
                GotoNow(folder: true);
                break;
            case CoverPlace.Tracks:
                Library.CloseAlbum();
                Library.View = LibView.Tracks;
                ShowLibrary?.Invoke();
                break;
            case CoverPlace.Network:
                ShowNetwork?.Invoke();
                break;
            case CoverPlace.Playlist playlist:
                Library.CloseAlbum();
                Library.View = LibView.Playlists;
                Playlists.Open(playlist.Id);
                ShowLibrary?.Invoke();
                break;
            default:
                GotoNow();
                break;
        }
    }

    /// <summary>The track on show is one of the library's: its folder can be shown.</summary>
    public bool NowInLibrary => Store.Shown is { } shown && Library.TrackOf(shown.Path) is not null;

    /// <summary>The way to the Now Playing section (the bar at the foot's queue key).</summary>
    public event Action? ShowPlayer;

    public void OpenPlayer() => ShowPlayer?.Invoke();

    /// <summary>The output panel was asked for (the signal card's way to Bit-perfect mode): the window opens it under its key.</summary>
    public event Action? ShowOutput;

    public void OpenOutput() => ShowOutput?.Invoke();

    /// <summary>What the headphone profiles are to open with, asked for and not yet opened (the hint's model, or --open=headphones).</summary>
    private string? headphones;

    /// <summary>The headphone profiles were asked for: the equalizer opens them (it is shown first).</summary>
    public event Action? HeadphonesAsked;

    /// <summary>Opens the headphone profiles on the equalizer page, with <paramref name="query"/> typed in the search.</summary>
    public void AskHeadphones(string query)
    {
        headphones = query;
        HeadphonesAsked?.Invoke();
    }

    /// <summary>What the profiles were asked for with, once: null when they weren't.</summary>
    public string? TakeHeadphones()
    {
        string? query = headphones;
        headphones = null;
        return query;
    }

    /// <summary>Back from the settings to the section they were opened over (the page's back arrow, Escape).</summary>
    public event Action? SettingsLeft;

    public void LeaveSettings() => SettingsLeft?.Invoke();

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

    /// <summary>
    /// The app is closing, on the UI thread: the place listening is at, the settings and the EQ's
    /// last edits go to the disk first (a moment at most), then the real core stops playing and
    /// gives the DAC back.
    /// </summary>
    public void Shutdown()
    {
        ShuttingDown = true;
        updateChecks?.Dispose();
        Updates.Stop();
        try
        {
            // (The EQ's edits not written yet go without the UI thread, which waits here; so do
            // the playlists' changes on their way.)
            Task.WaitAll([Store.KeepNowAsync(), settings.FlushAsync(), Eq.FlushForQuitAsync(), Playlists.FlushAsync()], SaveWait);
        }
        finally
        {
            // Whatever became of the saves, the DAC goes back to the system.
            Rust?.Shutdown();
        }
    }

    private static string VersionOf(Assembly assembly)
    {
        var v = assembly.GetName().Version;
        return v is null ? "0.0.0" : $"{v.Major}.{v.Minor}.{Math.Max(v.Build, 0)}";
    }
}
