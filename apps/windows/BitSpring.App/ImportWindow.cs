using BitSpring.App.Theme;
using BitSpring.Model;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Graphics;
using WinRT.Interop;

namespace BitSpring.App;

/// <summary>
/// What the first start of the website's or the Store's build shows while it takes the Tauri
/// app's settings over (<see cref="WebImport"/>), when that takes longer than a moment: a small
/// window with the app's name, a ring and a line saying so, until the main window opens with
/// those settings. In the system's language (the setting being brought over is not there yet).
/// </summary>
internal sealed partial class ImportWindow : Window
{
    /// <summary>How long a start waits before it shows this window: most reads are done by then.</summary>
    public static readonly TimeSpan After = TimeSpan.FromMilliseconds(700);

    private static readonly (double Width, double Height) Size = (440, 150);

    public ImportWindow(StartOptions options)
    {
        Handle = WindowNative.GetWindowHandle(this);
        var dictionaries = Dictionaries.Locate();
        var locale = options.Language is { } code ? UiLocale.OfCode(code) ?? UiLocale.Match(code) ?? UiLocale.English : UiLocale.Pick(UiLocale.SystemTags());
        var s = new Strings(locale, dictionaries);
        var resources = Application.Current.Resources;

        var root = new Grid
        {
            Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
            RequestedTheme = ElementTheme.Dark,
            FlowDirection = Ui.FlowOf(s),
            Padding = new Thickness(28, 0, 28, 6),
        };
        var line = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 16, VerticalAlignment = VerticalAlignment.Center };
        line.Children.Add(new ProgressRing { IsActive = true, Width = 22, Height = 22, Foreground = new SolidColorBrush(Palette.Porcelain) });
        line.Children.Add(new TextBlock
        {
            Text = s.T("native.importing"),
            TextWrapping = TextWrapping.Wrap,
            MaxWidth = Size.Width - 56 - 38,
            VerticalAlignment = VerticalAlignment.Center,
            FontFamily = (FontFamily)resources["BarlowRegular"],
            FontSize = 15,
            Foreground = new SolidColorBrush(Palette.Porcelain),
        });
        root.Children.Add(line);
        Content = root;

        Title = "BitSpring";
        AppWindow.SetIcon(Path.Join(AppContext.BaseDirectory, "Assets", "BitSpring.ico"));
        SystemBackdrop = Backdrops.Best(root);
        if (AppWindow.Presenter is OverlappedPresenter presenter)
        {
            presenter.IsResizable = false;
            presenter.IsMaximizable = false;
        }
        double scale = Win32.GetDpiForWindow(Handle) / 96.0;
        var area = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Primary).WorkArea;
        int width = (int)Math.Round(Size.Width * scale);
        int height = (int)Math.Round(Size.Height * scale);
        AppWindow.MoveAndResize(new RectInt32(area.X + (area.Width - width) / 2, area.Y + (area.Height - height) / 2, width, height));
    }

    public nint Handle { get; }

#if DEBUG
    /// <summary>For a snapshot (<c>--open=importing</c>): shown out of sight, as the main window's <c>--background</c>.</summary>
    public void ShowInBackground()
    {
        AppWindow.IsShownInSwitchers = false;
        Win32.MakeUnseen(Handle);
        AppWindow.Show(activateWindow: false);
        AppWindow.MoveInZOrderAtBottom();
    }
#endif
}
