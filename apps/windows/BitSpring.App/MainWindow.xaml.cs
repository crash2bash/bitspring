using BitSpring.App.Pages;
using BitSpring.App.Theme;
using BitSpring.Model;
using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
using Windows.ApplicationModel.DataTransfer;
using Windows.Graphics;
using Windows.Storage;
using Windows.System;
using Windows.UI.Core;
using WinRT.Interop;

namespace BitSpring.App;

/// <summary>
/// The main window: our title bar on Mica, the sections, the pages. It makes the
/// <see cref="Session"/> (the real core needs its handle), keeps the store told whether it can be
/// seen, carries the player's keys (Space, the arrows) wherever focus is, takes files and folders
/// dropped on it, and shuts the core down when it closes.
/// </summary>
public sealed partial class MainWindow : Window
{
    /// <summary>The window's size at first (the mock's proportions), and the least it can be made, in DIPs.</summary>
    public static readonly (double Width, double Height) DefaultSize = (1100, 760);
    public static readonly (double Width, double Height) MinimumSize = (880, 600);

    /// <summary>How far the arrow keys move in the track.</summary>
    private const double SeekStep = 5;

    /// <summary>How often the open output panel looks for outputs again (DevicePicker.svelte's 3 s).</summary>
    private static readonly TimeSpan OutputSearchEvery = TimeSpan.FromSeconds(3);

    private readonly Session session;
    private readonly SignalPaint paint;
    private readonly nint hwnd;
    private Glow? outputGlow;
    private Action? refitInsets;
    private Microsoft.UI.Dispatching.DispatcherQueueTimer? outputSearch;
    private int section;
    /// <summary>The settings page is up, over <see cref="section"/> (the section it returns to).</summary>
    private bool inSettings;
    private bool closed;
    /// <summary>The session's start (state, settings, the start's own files): what a second start's files wait for.</summary>
    private Task started = Task.CompletedTask;
    private readonly StartOptions startedWith;

    public MainWindow(StartOptions options)
    {
        hwnd = WindowNative.GetWindowHandle(this);
        startedWith = options;
        session = Session.Start(options, hwnd, new DispatcherQueueUi(DispatcherQueue));
        InitializeComponent();

        Title = "BitSpring";
        AppWindow.SetIcon(Path.Join(AppContext.BaseDirectory, "Assets", "BitSpring.ico"));
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(AppTitleBar);
        AppTitleBar.Loaded += (_, _) =>
        {
            refitInsets = CaptionInsets.Mend(AppTitleBar, AppWindow);
            Fit.Watch(Sections, Wordmark, OutputNameWord, EnhancersLabel, EnhancersWord, RateWord);
        };
        PaintCaptionButtons();
        SystemBackdrop = Backdrops.Best(Root);
        PlaceWindow(options.Size);
        if (options.Background)
        {
            // Before it is shown: out of the taskbar and Alt+Tab, and never to be seen (see ShowInBackground).
            AppWindow.IsShownInSwitchers = false;
            Win32.MakeUnseen(hwnd);
        }

        paint = new SignalPaint(Application.Current.Resources);
        session.Paint = paint;
        Store.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName is nameof(PlayerStore.SignalState) or nameof(PlayerStore.Readout))
            {
                paint.Show(Store.SignalState, Store.Readout.Tone);
            }
            else if (e.PropertyName == nameof(PlayerStore.Strings))
            {
                // The language can turn the layout's direction (once its bindings have run).
                DispatcherQueue.TryEnqueue(() => refitInsets?.Invoke());
            }
            else if (e.PropertyName == nameof(PlayerStore.OutputDot))
            {
                outputGlow?.Recolor(Palette.Live(Store.OutputDot == SignalState.None ? SignalState.BitPerfect : Store.OutputDot), true);
            }
        };
        paint.Show(Store.SignalState, Store.Readout.Tone);
        OutputDot.Loaded += (_, _) => outputGlow ??= Glow.Under(OutputDotHost, OutputDot, Palette.Live(Store.OutputDot), 0.7f, 8, default);

        Root.KeyDown += OnKeyDown;
        VisibilityChanged += (_, e) => UpdateVisible(e.Visible);
        AppWindow.Changed += (_, e) =>
        {
            if (!closed && (e.DidPresenterChange || e.DidSizeChange))
            {
                UpdateVisible(AppWindow.IsVisible);
            }
        };
        Closed += (_, _) =>
        {
            closed = true;
            // (The sign-in page's window goes first, saying nothing: it can't keep the app alive
            // once the core is shut down.)
            if (login is { } window)
            {
                login = null;
                window.CloseNow();
            }
            session.SetVisible(false);
            session.Shutdown();
        };

        Store.PropertyChanged += (_, e) =>
        {
            if (e.PropertyName == nameof(PlayerStore.Shown))
            {
                ShowBar();
            }
        };
        session.GotoLibrary += where =>
        {
            Sections.SelectedItem = LibrarySection;
            session.Library.Goto(where);
        };
        session.ShowPlayer += () => Sections.SelectedItem = PlayerSection;
        session.ShowOutput += () => OutputFlyout.ShowAt(OutputKey);
        // A restore of the settings is staged: the app starts again to put it in place.
        session.Settings.RestartAsked += StartAgain;
        session.ShowLibrary += () => Sections.SelectedItem = LibrarySection;
        session.SettingsLeft += CloseSettings;
        OutputPanel.Done += () => OutputFlyout.Hide();
        EnhancersPanel.OpenEqualizer += () =>
        {
            EnhancersFlyout.Hide();
            Sections.SelectedItem = EqualizerSection;
        };

        // (The command line can start in another section: --section=library, --view=, --open=album:…)
        section = options.StartSection;
        session.ShowStreaming += () => Sections.SelectedItem = StreamingSection;
        session.ShowNetwork += () => Sections.SelectedItem = NetworkSection;
        session.AbxAsked += OnAbxAsked;
        session.Updates.ReadyToQuit += OnUpdateReady;
        session.Streaming.PropertyChanged += (_, e) =>
        {
            // (A build without the services, or they went: away from their section.)
            if (e.PropertyName == nameof(StreamingStore.Available) && !session.Streaming.Available && section == StartOptions.StreamingSection && !inSettings)
            {
                Sections.SelectedItem = PlayerSection;
            }
            else if (e.PropertyName == nameof(StreamingStore.Login))
            {
                ShowLogin();
            }
        };
        Pages.Navigate(PageOf(section), null, new SuppressNavigationTransitionInfo());
        Sections.SelectedItem = Sections.Items[section];
        ShowBar();
        session.SetVisible(true);
        started = session.StartAsync();

        // (For a look at a panel: --open=output or --open=enhancers, with --snapshot-xaml. Kept
        // inside the window, where XAML's own picture of it can be taken: a window of its own
        // can't. --scroll=end shows its foot.)
        if (options.Open == "output")
        {
            OutputKey.Loaded += (_, _) =>
            {
                OutputFlyout.ShouldConstrainToRootBounds = true;
                OutputFlyout.ShowAt(OutputKey);
            };
        }
        else if (options.Open == "enhancers")
        {
            EnhancersKey.Loaded += (_, _) =>
            {
                EnhancersFlyout.ShouldConstrainToRootBounds = true;
                if (options.ScrollToEnd)
                {
                    EnhancersFlyout.Opened += (_, _) => EnhancersPanel.LayoutUpdated += ScrollEnhancersOnce;
                }
                EnhancersFlyout.ShowAt(EnhancersKey);
            };
        }
        else if (options.Open == "settings")
        {
            Root.Loaded += (_, _) => OpenSettings();
        }
        if (options.Snapshot is { } path)
        {
            _ = Snapshot.TakeAsync(this, hwnd, path, options.SnapshotXaml);
        }
    }

    public PlayerStore Store => session.Store;

    public StreamingStore Streaming => session.Streaming;

    public PlaylistStore Playlists => session.Playlists;

    public UpdateStore Updates => session.Updates;

    public CrashStore Crashes => session.Crashes;

    /// <summary>Whether the title bar is short of room (the keys then drop their second words).</summary>
    public TitleFit Fit { get; } = new();

    // MARK: The window

    /// <summary>
    /// The caption buttons are the system's, drawn over our title bar: told the brand's
    /// porcelain on the dark (they follow the system's light or dark setting otherwise, not the
    /// app's), with the system's hover and press fills.
    /// </summary>
    private void PaintCaptionButtons()
    {
        var bar = AppWindow.TitleBar;
        bar.PreferredHeightOption = TitleBarHeightOption.Tall;
        bar.ButtonBackgroundColor = Colors.Transparent;
        bar.ButtonInactiveBackgroundColor = Colors.Transparent;
        bar.ButtonForegroundColor = Palette.Porcelain;
        bar.ButtonInactiveForegroundColor = Palette.MistDim;
        bar.ButtonHoverBackgroundColor = Windows.UI.Color.FromArgb(0x0F, 0xFF, 0xFF, 0xFF);
        bar.ButtonHoverForegroundColor = Colors.White;
        bar.ButtonPressedBackgroundColor = Windows.UI.Color.FromArgb(0x0A, 0xFF, 0xFF, 0xFF);
        bar.ButtonPressedForegroundColor = Palette.Mist;
    }

    /// <summary>The window's size (the default, or the command line's) on the screen it opens on, centred in its work area; and its minimum.</summary>
    private void PlaceWindow((double Width, double Height)? asked)
    {
        double scale = Win32.GetDpiForWindow(hwnd) / 96.0;
        if (AppWindow.Presenter is OverlappedPresenter presenter)
        {
            presenter.PreferredMinimumWidth = (int)Math.Round(MinimumSize.Width * scale);
            presenter.PreferredMinimumHeight = (int)Math.Round(MinimumSize.Height * scale);
        }
        var (w, h) = asked switch
        {
            null => DefaultSize,
            { Width: 0, Height: 0 } => MinimumSize,
            { } size => (Math.Max(size.Width, MinimumSize.Width), Math.Max(size.Height, MinimumSize.Height)),
        };
        var area = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Primary).WorkArea;
        int width = Math.Min((int)Math.Round(w * scale), area.Width);
        int height = Math.Min((int)Math.Round(h * scale), area.Height);
        AppWindow.MoveAndResize(new RectInt32(area.X + (area.Width - width) / 2, area.Y + (area.Height - height) / 2, width, height));
    }

    /// <summary>
    /// For <see cref="StartOptions.Background"/>: shows the window without activating it, at the
    /// bottom of the windows, and unseen. It stays where it would open (off every screen Windows
    /// gives a window 96 DPI, and the content would be laid out at the wrong scale), but wholly
    /// transparent, click-through and never to be activated (<see cref="Win32.MakeUnseen"/>):
    /// XAML still lays it out and draws it, for <c>--snapshot-xaml</c>.
    /// </summary>
    public void ShowInBackground()
    {
        AppWindow.Show(activateWindow: false);
        AppWindow.MoveInZOrderAtBottom();
        // A window's compiled bindings start when it is first activated, which this one never is
        // (the title bar's words and the output's dot stayed blank): start them here.
        Bindings.Initialize();
    }

    /// <summary>
    /// What a second start of this build asked for (<see cref="SingleInstance"/>): its files and
    /// folders queued after the start's own, never played, and the window brought forward
    /// (restored if minimised), unless this one runs out of sight.
    /// </summary>
    public async void TakeSecondStart(StartOptions asked)
    {
        if (closed)
        {
            return;
        }
        if (SingleInstance.BringsForward(startedWith))
        {
            if (AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized } presenter)
            {
                presenter.Restore();
            }
            Activate();
            _ = Win32.SetForegroundWindow(hwnd);
        }
        if (asked.Paths.Count > 0)
        {
            await started;
            if (!closed && !session.ShuttingDown)
            {
                await session.Store.AddPathsAsync(asked.Paths, play: false);
            }
        }
    }

    /// <summary>Seen unless minimised or hidden: the store polls and the meters draw only then.</summary>
    private void UpdateVisible(bool shown)
    {
        if (closed)
        {
            return;
        }
        bool minimised = AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized };
        session.SetVisible(shown && !minimised);
    }

    // MARK: The sections

    private void OnSectionChanged(SelectorBar sender, SelectorBarSelectionChangedEventArgs args)
    {
        int next = sender.Items.IndexOf(sender.SelectedItem);
        if (next < 0 || (next == section && !inSettings))
        {
            return;
        }
        inSettings = false;
        // The page slides in from the side of the section chosen (the system's own transition).
        bool forward = next > section;
        if (Root.FlowDirection == FlowDirection.RightToLeft)
        {
            forward = !forward;
        }
        NavigationTransitionInfo slide = Motion.Enabled
            ? new SlideNavigationTransitionInfo { Effect = forward ? SlideNavigationTransitionEffect.FromRight : SlideNavigationTransitionEffect.FromLeft }
            : new SuppressNavigationTransitionInfo();
        section = next;
        Pages.Navigate(PageOf(next), null, slide);
        ShowBar();
    }

    /// <summary>Now Playing, the Library, Streaming, the Network, the Equalizer (<see cref="StartOptions.PlayerSection"/> and on).</summary>
    private static Type PageOf(int section) => section switch
    {
        StartOptions.PlayerSection => typeof(NowPlayingPage),
        StartOptions.LibrarySection => typeof(LibraryPage),
        StartOptions.StreamingSection => typeof(StreamingPage),
        StartOptions.NetworkSection => typeof(NetworkPage),
        _ => typeof(EqualizerPage),
    };

    // MARK: The sign-in page

    private LoginWindow? login;

    /// <summary>
    /// The service's sign-in page, in a window of the app's own (WebView2), while the core waits
    /// for it (wherever the listener has gone meanwhile); it goes when the model has its answer.
    /// Never opened by an option, nor by the stand-in: only the listener's Sign in on the real core.
    /// </summary>
    private void ShowLogin()
    {
        if (session.Streaming.Login is { } page)
        {
            if (login is null && session.Rust is not null && !closed)
            {
                var window = new LoginWindow(page, session.Streaming, Store.Strings, () => !closed && !session.ShuttingDown);
                window.Closed += (_, _) =>
                {
                    if (login == window)
                    {
                        login = null;
                    }
                };
                login = window;
                window.Activate();
            }
        }
        else if (login is { } shown)
        {
            login = null;
            shown.CloseQuietly();
        }
    }

    // MARK: The blind test

    private AbxDialog? abxDialog;

    /// <summary>How long a dialog asked to close may take to go, before the blind test's is tried anyway.</summary>
    private static readonly TimeSpan DialogGoneWait = TimeSpan.FromSeconds(2);

    /// <summary>
    /// A blind test asked for: its dialog over the window. One dialog at a time: any other up is
    /// closed first and waited for until it has gone. If the test's still can't show, the window
    /// says so for a moment (the request never just vanishes). With the window closed, nothing
    /// more is asked of the core (the test isn't stopped into a track playing on).
    /// </summary>
    private async void OnAbxAsked(AbxRequest request)
    {
        if (abxDialog is not null || session.Abx.IsOpen || Root.XamlRoot is null || closed)
        {
            return;
        }
        if (EnhancersFlyout.IsOpen)
        {
            EnhancersFlyout.Hide();
        }
        var dialog = new AbxDialog(session, request) { XamlRoot = Root.XamlRoot };
        abxDialog = dialog;
        Exception? failed = null;
        bool shown = false;
        try
        {
            for (int attempt = 0; attempt < 3 && !shown && !closed; attempt++)
            {
                await OtherDialogsGoneAsync(dialog);
                try
                {
                    await dialog.ShowAsync();
                    shown = true;
                }
                catch (Exception e)
                {
                    // (Another dialog came up meanwhile: it is closed in turn, then the test's again.)
                    failed = e;
                }
            }
            if (!shown && !closed)
            {
                dialog.Forget();
                session.Playlists.Tell(Store.Strings.T("abx.failed", ("error", failed?.Message ?? "")));
            }
        }
        finally
        {
            abxDialog = null;
            if (!closed && !session.ShuttingDown)
            {
                await session.Abx.CloseAsync();
            }
        }
    }

    /// <summary>Every other dialog up is asked to close, and waited for until it has (a moment at most).</summary>
    private async Task OtherDialogsGoneAsync(ContentDialog keep)
    {
        if (Root.XamlRoot is null)
        {
            return;
        }
        var gone = new List<Task>();
        foreach (var popup in VisualTreeHelper.GetOpenPopupsForXamlRoot(Root.XamlRoot))
        {
            if (popup.Child is ContentDialog open && open != keep)
            {
                var closedNow = new TaskCompletionSource();
                open.Closed += (_, _) => closedNow.TrySetResult();
                open.Hide();
                gone.Add(closedNow.Task);
            }
        }
        if (gone.Count > 0)
        {
            try
            {
                await Task.WhenAll(gone).WaitAsync(DialogGoneWait);
            }
            catch (TimeoutException)
            {
            }
            // (Its closing animation ends after Closed: the popup is gone a frame later.)
            await Task.Delay(60);
        }
    }

    /// <summary>The bar at the foot: in the Library and the Equalizer while there is a track (Now Playing shows it whole; the settings have none).</summary>
    private void ShowBar() => Bar.Visibility = !inSettings && section != 0 && Store.Shown is not null ? Visibility.Visible : Visibility.Collapsed;

    // MARK: The headphone hint

    /// <summary>The hint's Choose: it has done its job (not offered here again), the profiles open on the equalizer with the model typed in.</summary>
    private void OnEqHintPick(object sender, RoutedEventArgs e)
    {
        if (Store.EqHint is not { } model)
        {
            return;
        }
        Store.DismissEqHint(Store.SelectedKey);
        if (inSettings)
        {
            CloseSettings();
        }
        Sections.SelectedItem = EqualizerSection;
        session.AskHeadphones(model);
    }

    private void OnEqHintDismiss(object sender, RoutedEventArgs e) => Store.DismissEqHint(Store.SelectedKey);

    // MARK: The crash report

    private void OnCrashShow(object sender, RoutedEventArgs e) => Crashes.ToggleShown();

    private void OnCrashCopy(object sender, RoutedEventArgs e) => Crashes.Copy(text =>
    {
        var package = new DataPackage();
        package.SetText(text);
        Clipboard.SetContent(package);
    });

    private void OnCrashDelete(object sender, RoutedEventArgs e) => _ = Crashes.DismissAsync();

    // MARK: The update notice

    private void OnWhatsNew(object sender, RoutedEventArgs e) =>
        UpdateNotes.Visibility = UpdateNotes.Visibility == Visibility.Visible ? Visibility.Collapsed : Visibility.Visible;

    private void OnUpdateInstall(object sender, RoutedEventArgs e) => _ = Updates.InstallAsync();

    private void OnUpdateLater(object sender, RoutedEventArgs e) => Updates.Later();

    /// <summary>
    /// The update is downloaded and checked: the window closes as on any close (the place, the
    /// settings and the EQ saved first, then the core shut down, which starts the installer); the
    /// installer waits for the app to be gone, then starts the new version.
    /// </summary>
    private void OnUpdateReady()
    {
        if (!closed)
        {
            Close();
        }
    }

    // MARK: The settings

    /// <summary>The gear: the settings page in the content, or (on it) back to the section it opened over.</summary>
    private void OnSettingsClick(object sender, RoutedEventArgs e)
    {
        if (inSettings)
        {
            CloseSettings();
        }
        else
        {
            OpenSettings();
        }
    }

    /// <summary>The settings page comes in over the section shown; no section is chosen while it is up.</summary>
    private void OpenSettings()
    {
        if (inSettings)
        {
            return;
        }
        inSettings = true;
        NavigationTransitionInfo drill = Motion.Enabled ? new DrillInNavigationTransitionInfo() : new SuppressNavigationTransitionInfo();
        Pages.Navigate(typeof(SettingsPage), null, drill);
        Sections.SelectedItem = null;
        ShowBar();
    }

    /// <summary>Back to the section the settings were opened over.</summary>
    private void CloseSettings()
    {
        if (!inSettings)
        {
            return;
        }
        inSettings = false;
        NavigationTransitionInfo back = Motion.Enabled ? new DrillInNavigationTransitionInfo() : new SuppressNavigationTransitionInfo();
        Pages.Navigate(PageOf(section), null, back);
        // (The section is the one shown: choosing it again navigates nowhere.)
        Sections.SelectedItem = Sections.Items[section];
        ShowBar();
        SettingsKey.Focus(FocusState.Programmatic);
    }

    // MARK: The Enhancers panel

    /// <summary>Open, the panel fits in the window (it scrolls inside) and asks how much of the library is measured.</summary>
    private void OnEnhancersOpening(object sender, object e)
    {
        EnhancersPanel.FitHeight(Root.ActualHeight - AppTitleBar.ActualHeight - 24);
        session.Enhancers.SetOpen(true);
    }

    private void OnEnhancersClosed(object sender, object e) => session.Enhancers.SetOpen(false);

    private void ScrollEnhancersOnce(object? sender, object e)
    {
        EnhancersPanel.LayoutUpdated -= ScrollEnhancersOnce;
        DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, EnhancersPanel.ScrollToEnd);
    }

    // MARK: The output panel

    /// <summary>Open, the panel looks for outputs (network players included) now and every 3 s.</summary>
    private void OnOutputOpening(object sender, object e)
    {
        OutputPanel.FitHeight(Root.ActualHeight - AppTitleBar.ActualHeight - 52);
        session.Output.SetOpen(true);
        _ = Store.RefreshDevicesAsync(search: true);
        if (outputSearch is null)
        {
            outputSearch = DispatcherQueue.CreateTimer();
            outputSearch.Interval = OutputSearchEvery;
            outputSearch.Tick += (_, _) => _ = Store.RefreshDevicesAsync(search: true);
        }
        outputSearch.Start();
    }

    private void OnOutputClosed(object sender, object e)
    {
        outputSearch?.Stop();
        session.Output.SetOpen(false);
    }

    // MARK: Dropped files

    /// <summary>Files or folders over the window: they would go into the queue (the web page's words).</summary>
    private void OnDragOver(object sender, DragEventArgs e)
    {
        if (!e.DataView.Contains(StandardDataFormats.StorageItems))
        {
            return;
        }
        e.AcceptedOperation = DataPackageOperation.Copy;
        e.DragUIOverride.Caption = Store.Strings.T("queue.drop");
        e.DragUIOverride.IsGlyphVisible = false;
    }

    /// <summary>Dropped: into the queue, the first played if nothing is (the web page's drop).</summary>
    private async void OnDrop(object sender, DragEventArgs e)
    {
        if (!e.DataView.Contains(StandardDataFormats.StorageItems))
        {
            return;
        }
        var deferral = e.GetDeferral();
        IReadOnlyList<IStorageItem> items;
        try
        {
            items = await e.DataView.GetStorageItemsAsync();
        }
        catch (Exception)
        {
            // (Items the source couldn't hand over: nothing to add.)
            return;
        }
        finally
        {
            deferral.Complete();
        }
        string[] paths = [.. items.Select(i => i.Path).Where(p => !string.IsNullOrEmpty(p))];
        if (paths.Length > 0)
        {
            await Store.AddPathsAsync(paths);
        }
    }

    // MARK: The player's keys

    /// <summary>A field has the focus: a letter is typed, not a key of the player's.</summary>
    private bool Typing() =>
        Root.XamlRoot is { } root && FocusManager.GetFocusedElement(root) is TextBox or PasswordBox or RichEditBox or AutoSuggestBox or NumberBox;

    /// <summary>
    /// Space plays and pauses, ← and → move 5 s in the track, Ctrl+← and Ctrl+→ go to the
    /// previous and next track: anywhere in the window, unless the control with focus took the
    /// key itself (a focused button presses on Space, the seek bar moves on the arrows, the queue
    /// moves its focus).
    /// </summary>
    private void OnKeyDown(object sender, KeyRoutedEventArgs e)
    {
        bool ctrl = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(CoreVirtualKeyStates.Down);
        bool other = InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Menu).HasFlag(CoreVirtualKeyStates.Down)
            || InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(CoreVirtualKeyStates.Down);
        // (A blind test has the keys: its dialog's own.)
        if (other || Store.InBlindTest)
        {
            return;
        }
        switch (e.Key)
        {
            case VirtualKey.Space when !ctrl:
                Store.TogglePauseCommand.Execute(null);
                break;
            // (While the output's left/right check plays, only the play key, which stops it.)
            case VirtualKey.Left or VirtualKey.Right when Store.Testing:
                break;
            case VirtualKey.Left when ctrl:
                Store.PreviousCommand.Execute(null);
                break;
            case VirtualKey.Right when ctrl:
                Store.NextCommand.Execute(null);
                break;
            case VirtualKey.Left or VirtualKey.Right when Store.Shown is not null && Store.Duration > 0:
                double by = e.Key == VirtualKey.Right ? SeekStep : -SeekStep;
                Store.SeekCommand.Execute(Math.Clamp(Store.PositionNow() + by, 0, Store.Duration));
                break;
            // L: the lyrics on or off, and the Now Playing screen where they show (+page.svelte's key).
            case VirtualKey.L when !ctrl && session.Lyrics.CanShow && !Typing():
                session.Lyrics.Toggle();
                if (inSettings || section != 0)
                {
                    session.OpenPlayer();
                }
                break;
            default:
                return;
        }
        e.Handled = true;
    }

    /// <summary>
    /// The settings' restore is staged (Settings → Backup): this build starts again, with this
    /// start's options and told to wait for this process (<see cref="SingleInstance.RestartArguments"/>),
    /// and this window closes, which puts the place and the settings on the disk and shuts the
    /// core down (<see cref="Session.Shutdown"/>); the new start then puts the backup in place
    /// before anything reads it. The same in the installer's build and the Store's (a process
    /// started from a packaged app is of its package too). If the new start can't be made, the
    /// app stays, and the page says the restore waits for the next start.
    /// </summary>
    private void StartAgain()
    {
        if (closed)
        {
            return;
        }
        try
        {
            var start = new System.Diagnostics.ProcessStartInfo(Environment.ProcessPath ?? throw new InvalidOperationException("no program path"))
            {
                UseShellExecute = false,
                WorkingDirectory = AppContext.BaseDirectory,
            };
            foreach (string arg in SingleInstance.RestartArguments(Environment.GetCommandLineArgs()[1..], Environment.ProcessId))
            {
                start.ArgumentList.Add(arg);
            }
            using var started = System.Diagnostics.Process.Start(start);
        }
        catch (Exception e) when (e is System.ComponentModel.Win32Exception or InvalidOperationException or IOException)
        {
            session.Settings.RestoreWaits();
            return;
        }
        Close();
    }
}

/// <summary>
/// The room the TitleBar control keeps for the caption buttons, put right. The control sizes its
/// two padding columns from AppWindowTitleBar's LeftInset and RightInset, which are physical
/// pixels, as if they were DIPs (Windows App SDK 2.7): at 150% it kept 216 DIPs where the buttons
/// take 144, and the sections were left short. And right to left it mirrors its columns while
/// the buttons stay where they are, on the window's right: its leading column is then the one
/// beside them. Each time it sets a column, the column is set again to the inset of the side it
/// is on, over the window's scale.
/// </summary>
internal static class CaptionInsets
{
    /// <summary>Puts the columns right and keeps them so; what it returns does it again (after the direction changes).</summary>
    public static Action? Mend(TitleBar bar, AppWindow window)
    {
        if (VisualTreeHelper.GetChildrenCount(bar) == 0 || VisualTreeHelper.GetChild(bar, 0) is not Grid layout
            || layout.FindName("LeftPaddingColumn") is not ColumnDefinition leading
            || layout.FindName("RightPaddingColumn") is not ColumnDefinition trailing)
        {
            return null;
        }
        void Fit(ColumnDefinition column, bool isLeading)
        {
            bool mirrored = bar.FlowDirection == FlowDirection.RightToLeft;
            int inset = isLeading != mirrored ? window.TitleBar.LeftInset : window.TitleBar.RightInset;
            double width = inset / (bar.XamlRoot?.RasterizationScale ?? 1);
            if (column.Width.Value != width)
            {
                column.Width = new GridLength(width);
            }
        }
        void FitBoth()
        {
            Fit(leading, true);
            Fit(trailing, false);
        }
        leading.RegisterPropertyChangedCallback(ColumnDefinition.WidthProperty, (_, _) => Fit(leading, true));
        trailing.RegisterPropertyChangedCallback(ColumnDefinition.WidthProperty, (_, _) => Fit(trailing, false));
        FitBoth();
        return FitBoth;
    }
}

/// <summary>
/// Whether the title bar has room for the sections whole: when they would be cut short (a narrow
/// window, a long language, a DAC with a long name) the keys' second words go first (what the
/// Enhancers do, the rate), then the output's name gives way, down to a few words and an
/// ellipsis, then the Enhancers key's word gives way to its sign, then the brand's name (the
/// narrowest window, in a long language); all come back, in the other order, once there is room.
/// </summary>
public sealed partial class TitleFit : System.ComponentModel.INotifyPropertyChanged
{
    /// <summary>Room to spare before the words come back, so the bar doesn't flick between the two.</summary>
    private const double Slack = 12;

    /// <summary>The keys' spacing, which goes with each word.</summary>
    private const double Spacing = 8;

    /// <summary>The output's name at most, and the least it gives way to (a word or two, then "…").</summary>
    private const double NameFull = 220;
    private const double NameLeast = 96;

    /// <summary>The Enhancers key's sign, in place of its word.</summary>
    private const double SignWidth = 16;

    /// <summary>The brand's sign and name stand this far apart (the left header's spacing).</summary>
    private const double BrandSpacing = 10;

    private SelectorBar? sections;
    private FrameworkElement? wordmark;
    private TextBlock? name;
    private FrameworkElement? enhancers;
    private FrameworkElement[] words = [];
    private double freed;
    private double tightFreed;
    private double bareFreed;

    public event System.ComponentModel.PropertyChangedEventHandler? PropertyChanged;

    /// <summary>The keys' second words are gone (and the output's name may be cut short).</summary>
    public bool Compact { get; private set; }

    /// <summary>Shorter still: the Enhancers key shows its sign, not its word.</summary>
    public bool Tight { get; private set; }

    /// <summary>The shortest: the brand's sign without its name.</summary>
    public bool Bare { get; private set; }

    /// <summary>Follows the room the title bar gives the sections (its content).</summary>
    public void Watch(SelectorBar bar, FrameworkElement brandName, TextBlock outputName, FrameworkElement enhancersWord, params FrameworkElement[] secondWords)
    {
        sections = bar;
        wordmark = brandName;
        name = outputName;
        enhancers = enhancersWord;
        words = secondWords;
        if (VisualTreeHelper.GetParent(bar) is FrameworkElement presenter && VisualTreeHelper.GetParent(presenter) is FrameworkElement room)
        {
            room.SizeChanged += (_, e) => Check(e.NewSize.Width);
            Check(room.ActualWidth);
        }
    }

    private void Check(double room)
    {
        if (sections is null || room <= 0)
        {
            return;
        }
        // The items keep their natural widths even when the bar is cut: their sum is what it needs.
        double needed = sections.Padding.Left + sections.Padding.Right;
        foreach (var item in sections.Items)
        {
            needed += item.ActualWidth + item.Margin.Left + item.Margin.Right;
        }
        double spare = room - needed;
        if (!Compact)
        {
            if (spare >= 0)
            {
                return;
            }
            freed = words.Sum(word => word.Visibility == Visibility.Visible ? word.ActualWidth + Spacing : 0);
            Set(true);
            // (Words that were shown: the room changes, and the next look goes on from there. None
            // shown: nothing moves, so this one goes on.)
            if (freed > 0)
            {
                return;
            }
        }
        // Down to the brand's sign: its name comes back first, once that fits.
        if (Bare)
        {
            if (spare - bareFreed >= Slack)
            {
                SetBare(false);
            }
            return;
        }
        // The Enhancers key is down to its sign: still short, the brand's name goes too; with room,
        // the key gets its word back first.
        if (Tight)
        {
            if (spare < 0 && wordmark is not null)
            {
                bareFreed = wordmark.ActualWidth + BrandSpacing;
                SetBare(true);
            }
            else if (spare - tightFreed >= Slack)
            {
                SetTight(false);
            }
            return;
        }
        // The second words are gone: the name takes what is short or spare (the room changes by as
        // much, so the next look finds nothing to do).
        if (name is not null)
        {
            double fit = Math.Clamp(name.ActualWidth + spare, NameLeast, NameFull);
            if (Math.Abs(fit - name.MaxWidth) >= 1)
            {
                // (Only a name cut shorter, or one cut that now gets more, moves the bar: then the
                // room changes and the next look goes on from there.)
                bool moves = fit < name.ActualWidth - 0.5 || (name.IsTextTrimmed && fit > name.ActualWidth + 0.5);
                name.MaxWidth = fit;
                if (moves)
                {
                    return;
                }
            }
        }
        // The name is as short as it goes and the sections are still cut: the word gives way to its sign.
        if (spare < 0)
        {
            if (enhancers is not null)
            {
                tightFreed = Math.Max(0, enhancers.ActualWidth - SignWidth);
                SetTight(true);
            }
            return;
        }
        bool nameWhole = name is null || name.MaxWidth >= NameFull || !name.IsTextTrimmed;
        if (nameWhole && spare - freed >= Slack)
        {
            Set(false);
        }
    }

    private void SetBare(bool bare)
    {
        Bare = bare;
        PropertyChanged?.Invoke(this, new(nameof(Bare)));
    }

    private void SetTight(bool tight)
    {
        Tight = tight;
        PropertyChanged?.Invoke(this, new(nameof(Tight)));
    }

    private void Set(bool compact)
    {
        Compact = compact;
        PropertyChanged?.Invoke(this, new(nameof(Compact)));
    }
}

/// <summary>
/// The window's material: Mica where the system has it (Windows 11), else the brand's ground,
/// solid (Windows 10, which has no Mica; acrylic would let the desktop through in colours the
/// design never meant).
/// </summary>
internal static class Backdrops
{
    public static SystemBackdrop? Best(Panel root)
    {
        if (Microsoft.UI.Composition.SystemBackdrops.MicaController.IsSupported())
        {
            return new MicaBackdrop { Kind = Microsoft.UI.Composition.SystemBackdrops.MicaKind.Base };
        }
        root.Background = new SolidColorBrush(Palette.Ground);
        return null;
    }
}
