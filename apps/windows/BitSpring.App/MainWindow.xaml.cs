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
    private bool closed;

    public MainWindow(StartOptions options)
    {
        hwnd = WindowNative.GetWindowHandle(this);
        session = Session.Start(options, hwnd, new DispatcherQueueUi(DispatcherQueue));
        InitializeComponent();

        Title = "BitSpring";
        AppWindow.SetIcon(Path.Join(AppContext.BaseDirectory, "Assets", "BitSpring.ico"));
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(AppTitleBar);
        AppTitleBar.Loaded += (_, _) =>
        {
            refitInsets = CaptionInsets.Mend(AppTitleBar, AppWindow);
            Fit.Watch(Sections, EnhancersWord, RateWord);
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

        // (The command line can start in another section: --section=library, --view=, --open=album:…)
        section = options.OpenAlbum is not null || options.Open == "folders" || options.View is not null ? 1 : options.Section;
        Pages.Navigate(PageOf(section), null, new SuppressNavigationTransitionInfo());
        Sections.SelectedItem = Sections.Items[section];
        ShowBar();
        session.SetVisible(true);
        _ = session.StartAsync();

        if (options.Open == "output")
        {
            // (For a look at the panel: --open=output, with --snapshot-xaml. Kept inside the
            // window, where XAML's own picture of it can be taken: a window of its own can't.)
            OutputKey.Loaded += (_, _) =>
            {
                OutputFlyout.ShouldConstrainToRootBounds = true;
                OutputFlyout.ShowAt(OutputKey);
            };
        }
        if (options.Snapshot is { } path)
        {
            _ = Snapshot.TakeAsync(this, hwnd, path, options.SnapshotXaml);
        }
    }

    public PlayerStore Store => session.Store;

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
        if (next < 0 || next == section)
        {
            return;
        }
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
        Pages.Navigate(PageOf(next), next == 2 ? PlaceholderPage.Equalizer : null, slide);
        ShowBar();
    }

    /// <summary>Now Playing, the Library, the Equalizer (a placeholder until its stage).</summary>
    private static Type PageOf(int section) => section switch
    {
        0 => typeof(NowPlayingPage),
        1 => typeof(LibraryPage),
        _ => typeof(PlaceholderPage),
    };

    /// <summary>The bar at the foot: in the Library and the Equalizer while there is a track (Now Playing shows it whole).</summary>
    private void ShowBar() => Bar.Visibility = section != 0 && Store.Shown is not null ? Visibility.Visible : Visibility.Collapsed;

    // MARK: The output panel

    /// <summary>Open, the panel looks for outputs (network players included) now and every 3 s.</summary>
    private void OnOutputOpening(object sender, object e)
    {
        _ = Store.RefreshDevicesAsync(search: true);
        if (outputSearch is null)
        {
            outputSearch = DispatcherQueue.CreateTimer();
            outputSearch.Interval = OutputSearchEvery;
            outputSearch.Tick += (_, _) => _ = Store.RefreshDevicesAsync(search: true);
        }
        outputSearch.Start();
    }

    private void OnOutputClosed(object sender, object e) => outputSearch?.Stop();

    /// <summary>An output picked: played on from now on, and the panel closes (as the web page's does).</summary>
    private void OnOutputClick(object sender, ItemClickEventArgs e)
    {
        if (e.ClickedItem is OutputRow row)
        {
            Store.PickDevice(row.Uid);
            OutputFlyout.Hide();
        }
    }

    private void OnExclusiveToggled(object sender, RoutedEventArgs e) => Store.PickExclusive(ExclusiveSwitch.IsOn);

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
        if (other)
        {
            return;
        }
        switch (e.Key)
        {
            case VirtualKey.Space when !ctrl:
                Store.TogglePauseCommand.Execute(null);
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
            default:
                return;
        }
        e.Handled = true;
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
/// Whether the title bar has room for the keys' second words (what the Enhancers do, the rate):
/// when the sections would be cut short (a narrow window, a long language) they go, and they come
/// back once there is room for them again.
/// </summary>
public sealed partial class TitleFit : System.ComponentModel.INotifyPropertyChanged
{
    /// <summary>Room to spare before the words come back, so the bar doesn't flick between the two.</summary>
    private const double Slack = 12;

    /// <summary>The keys' spacing, which goes with each word.</summary>
    private const double Spacing = 8;

    private SelectorBar? sections;
    private FrameworkElement[] words = [];
    private double freed;

    public event System.ComponentModel.PropertyChangedEventHandler? PropertyChanged;

    public bool Compact { get; private set; }

    /// <summary>Follows the room the title bar gives the sections (its content).</summary>
    public void Watch(SelectorBar bar, params FrameworkElement[] secondWords)
    {
        sections = bar;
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
        if (!Compact && room < needed)
        {
            freed = words.Sum(word => word.Visibility == Visibility.Visible ? word.ActualWidth + Spacing : 0);
            Set(true);
        }
        else if (Compact && room - freed >= needed + Slack)
        {
            Set(false);
        }
    }

    private void Set(bool compact)
    {
        Compact = compact;
        PropertyChanged?.Invoke(this, new(nameof(Compact)));
    }
}

/// <summary>The window's material: Mica where the system has it, else Desktop Acrylic, else the brand's ground.</summary>
internal static class Backdrops
{
    public static SystemBackdrop? Best(Panel root)
    {
        if (Microsoft.UI.Composition.SystemBackdrops.MicaController.IsSupported())
        {
            return new MicaBackdrop { Kind = Microsoft.UI.Composition.SystemBackdrops.MicaKind.Base };
        }
        if (Microsoft.UI.Composition.SystemBackdrops.DesktopAcrylicController.IsSupported())
        {
            return new DesktopAcrylicBackdrop();
        }
        // (Windows 10 without either: the ground the brand is drawn on.)
        root.Background = new SolidColorBrush(Palette.Ground);
        return null;
    }
}
